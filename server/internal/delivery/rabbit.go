package delivery

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"sync/atomic"
	"time"

	amqp "github.com/rabbitmq/amqp091-go"
)

var lastPoll atomic.Int64

// Report readiness only after a successful DB scan on a live consumer.
func Ready() bool { return time.Since(time.Unix(lastPoll.Load(), 0)) < 10*time.Second }

const queue = "commerce.work"
const deadQueue = "commerce.dead"

type sender struct {
	ch       *amqp.Channel
	returns  <-chan amqp.Return
	confirms <-chan amqp.Confirmation
}

// Exactly one publish in flight on this channel. RabbitMQ sends a
// mandatory return before its corresponding publisher confirmation.
func (s sender) send(ctx context.Context, j job) error {
	body, _ := json.Marshal(j)
	if err := s.ch.PublishWithContext(ctx, "", queue, true, false, amqp.Publishing{DeliveryMode: amqp.Persistent, ContentType: "application/json", Body: body}); err != nil {
		return err
	}
	return s.confirm(ctx)
}

func (s sender) confirm(ctx context.Context) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case ack, ok := <-s.confirms:
		if !ok || !ack.Ack {
			return errors.New("publish not confirmed")
		}
		select {
		case <-s.returns:
			return errors.New("message not routed")
		default:
			return nil
		}
	}
}

func deliver(db *sql.DB, d amqp.Delivery) error {
	var j job
	if json.Unmarshal(d.Body, &j) != nil || !j.valid() {
		return d.Reject(false)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	dead, err := handle(ctx, db, j)
	if err != nil {
		// Reconnect with backoff. The unacked message is requeued by the broker.
		return err
	}
	if dead {
		return d.Reject(false)
	}
	return d.Ack(false)
}

func session(db *sql.DB, url string) error {
	conn, err := amqp.Dial(url)
	if err != nil {
		return err
	}
	defer func() { conn.CloseDeadline(time.Now().Add(3 * time.Second)) }()
	pub, err := conn.Channel()
	if err != nil {
		return err
	}
	sub, err := conn.Channel()
	if err != nil {
		return err
	}
	if _, err = pub.QueueDeclare(deadQueue, true, false, false, false, amqp.Table{
		"x-queue-type": "quorum", "x-max-length": int32(1000),
	}); err != nil {
		return err
	}
	if _, err = pub.QueueDeclare(queue, true, false, false, false, amqp.Table{
		"x-queue-type": "quorum", "x-max-length": int32(256), "x-overflow": "reject-publish",
		"x-delivery-limit": int32(5), "x-dead-letter-exchange": "", "x-dead-letter-routing-key": deadQueue,
	}); err != nil {
		return err
	}
	if err = pub.Confirm(false); err != nil {
		return err
	}
	s := sender{pub, pub.NotifyReturn(make(chan amqp.Return, 1)), pub.NotifyPublish(make(chan amqp.Confirmation, 1))}
	if err = sub.Qos(4, 0, false); err != nil {
		return err
	}
	messages, err := sub.Consume(queue, "", false, false, false, false, nil)
	if err != nil {
		return err
	}
	poll := time.NewTicker(100 * time.Millisecond)
	defer poll.Stop()
	scan := time.NewTicker(time.Second)
	defer scan.Stop()
	defer lastPoll.Store(0)
	log.Print("commerce worker connected")
	for {
		select {
		case d, ok := <-messages:
			if !ok {
				return errors.New("consumer stopped")
			}
			if err = deliver(db, d); err != nil {
				return err
			}
		case <-scan.C:
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			err = stage(ctx, db)
			if err == nil {
				lastPoll.Store(time.Now().Unix())
			}
			cancel()
			if err != nil {
				return err
			}
		case <-poll.C:
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			err = publishOne(ctx, db, s.send)
			cancel()
			if err != nil {
				return err
			}
		}
	}
}

func Run(db *sql.DB, url string) {
	for {
		if session(db, url) != nil {
			log.Print("commerce worker retry scheduled")
		}
		time.Sleep(2 * time.Second)
	}
}
