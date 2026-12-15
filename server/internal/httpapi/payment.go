package httpapi

import (
	"context"
	"database/sql"
	"errors"
	"log"
	"time"
)

type orderLock struct {
	id, buyer, epoch, total int64
	status                  string
	paid, expired           bool
}

func lockOrder(ctx context.Context, tx *sql.Tx, id int64) (orderLock, error) {
	o := orderLock{id: id}
	err := tx.QueryRowContext(ctx, `SELECT buyer_id,buyer_epoch,total_cents,status,paid_at IS NOT NULL
 FROM orders WHERE id=? FOR UPDATE`, id).Scan(&o.buyer, &o.epoch, &o.total, &o.status, &o.paid)
	if err == nil {
		// NOW() is evaluated at statement start. Check after any wait for the lock.
		err = tx.QueryRowContext(ctx, "SELECT expires_at<=NOW(6) FROM orders WHERE id=?", id).Scan(&o.expired)
	}
	return o, err
}

func checkEpoch(ctx context.Context, tx *sql.Tx, role string, id, expected int64) error {
	current, err := epoch(ctx, tx, role, id)
	if err != nil {
		return err
	}
	if expected != current {
		return conflict
	}
	return nil
}

var recheckout = errors.New("recheckout_required")

func (m *market) pay(r request) (any, error) {
	var closed bool
	err := m.write(r, func(tx *sql.Tx) error {
		o, err := lockOrder(r.ctx, tx, r.id)
		if err != nil {
			return err
		}
		if o.buyer != r.actor.ID {
			return sql.ErrNoRows
		}
		if o.paid {
			return nil
		}
		if o.status != "pending" {
			return recheckout
		}
		// Return the conflict only after committing the cancellation.
		// Rolling back here would strand all stores' reservations.
		closeUnpaid := func(cause error) error {
			if !errors.Is(cause, conflict) {
				return cause
			}
			closed = true
			return cancelPending(r.ctx, tx, o)
		}
		if o.expired {
			return closeUnpaid(conflict)
		}
		if err = checkEpoch(r.ctx, tx, "buyer", o.buyer, o.epoch); err != nil {
			return closeUnpaid(err)
		}
		rows, err := tx.QueryContext(r.ctx, "SELECT seller_id,seller_epoch FROM seller_orders WHERE order_id=? ORDER BY seller_id", o.id)
		if err != nil {
			return err
		}
		defer rows.Close()
		var stores [][2]int64
		for rows.Next() {
			var pair [2]int64
			if err = rows.Scan(&pair[0], &pair[1]); err != nil {
				return err
			}
			stores = append(stores, pair)
		}
		if err = rows.Err(); err != nil {
			return err
		}
		for _, pair := range stores {
			if err = checkEpoch(r.ctx, tx, "seller", pair[0], pair[1]); err != nil {
				return closeUnpaid(err)
			}
		}
		if _, err = tx.ExecContext(r.ctx, "INSERT INTO payments(order_id,amount_cents) VALUES(?,?)", o.id, o.total); err != nil {
			return err
		}
		if _, err = tx.ExecContext(r.ctx, "UPDATE seller_orders SET status='paid' WHERE order_id=?", o.id); err != nil {
			return err
		}
		res, err := tx.ExecContext(r.ctx, `UPDATE orders SET status='processing',paid_at=(SELECT paid_at FROM payments WHERE order_id=?)
 WHERE id=? AND expires_at>NOW(6)`, o.id, o.id)
		if err != nil {
			return err
		}
		if n, err := res.RowsAffected(); err != nil || n != 1 {
			return conflict
		}
		return nil
	})
	if err == nil && closed {
		return nil, recheckout
	}
	return nil, err
}

// Always called under the parent lock. Restore only reservations that
// never shipped, before changing their states in the same transaction.
func restore(ctx context.Context, tx *sql.Tx, order, child int64) error {
	rows, err := tx.QueryContext(ctx, `SELECT i.product_id,i.quantity FROM order_items i
 JOIN seller_orders s ON i.seller_order_id=s.id WHERE s.order_id=? AND (?=0 OR s.id=?)
 AND s.status IN ('pending','paid') ORDER BY i.product_id`, order, child, child)
	if err != nil {
		return err
	}
	defer rows.Close()
	var items []quote
	for rows.Next() {
		var q quote
		if err = rows.Scan(&q.Product, &q.Quantity); err != nil {
			return err
		}
		items = append(items, q)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	for _, q := range items {
		if _, err = tx.ExecContext(ctx, "UPDATE products SET stock=stock+?,revision=revision+1 WHERE id=?", q.Quantity, q.Product); err != nil {
			return err
		}
	}
	return nil
}

func cancelPending(ctx context.Context, tx *sql.Tx, o orderLock) error {
	if o.status == "cancelled" {
		return nil
	}
	if o.status != "pending" {
		return conflict
	}
	if err := restore(ctx, tx, o.id, 0); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE seller_orders SET status='cancelled' WHERE order_id=?", o.id); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, "UPDATE orders SET status='cancelled',cancelled_at=NOW(6) WHERE id=?", o.id)
	return err
}
func (m *market) cancel(r request) (any, error) {
	return nil, m.write(r, func(tx *sql.Tx) error {
		o, err := lockOrder(r.ctx, tx, r.id)
		if err != nil {
			return err
		}
		if o.buyer != r.actor.ID {
			return sql.ErrNoRows
		}
		return cancelPending(r.ctx, tx, o)
	})
}

func expireOne(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var id int64
	if err = tx.QueryRowContext(ctx, `SELECT id FROM orders WHERE status='pending' AND expires_at<=NOW(6)
 ORDER BY expires_at LIMIT 1 FOR UPDATE SKIP LOCKED`).Scan(&id); err != nil {
		return err
	}
	if err = cancelPending(ctx, tx, orderLock{id: id, status: "pending"}); err != nil {
		return err
	}
	return tx.Commit()
}

func ExpireOrders(db *sql.DB) {
	for {
		ctx, done := context.WithTimeout(context.Background(), 5*time.Second)
		err := expireOne(ctx, db)
		done()
		if err != nil {
			if !errors.Is(err, sql.ErrNoRows) {
				log.Print("order expiry retry scheduled")
			}
			time.Sleep(3 * time.Second)
		}
	}
}
