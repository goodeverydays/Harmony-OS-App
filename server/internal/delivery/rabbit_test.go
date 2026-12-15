package delivery

import (
	"context"
	amqp "github.com/rabbitmq/amqp091-go"
	"testing"
)

func TestConfirmation(t *testing.T) {
	for _, tc := range []struct {
		name              string
		ack, returned, ok bool
	}{
		{"routed", true, false, true},
		{"returned before ack", true, true, false},
		{"backpressure nack", false, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			returns := make(chan amqp.Return, 1)
			confirms := make(chan amqp.Confirmation, 1)
			if tc.returned {
				returns <- amqp.Return{}
			}
			confirms <- amqp.Confirmation{Ack: tc.ack}
			s := sender{returns: returns, confirms: confirms}
			if (s.confirm(context.Background()) == nil) != tc.ok {
				t.Fatal("incorrect confirm result")
			}
		})
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if (sender{}).confirm(ctx) == nil {
		t.Fatal("timeout must not mark delivery published")
	}
	closed := make(chan amqp.Confirmation)
	close(closed)
	if (sender{confirms: closed}).confirm(context.Background()) == nil {
		t.Fatal("unexpected close acknowledged")
	}
}
