package httpapi

import (
	"context"
	"database/sql"
	"errors"
)

// ApplyDelivery runs under the worker's receipt lock at READ COMMITTED.
// A large ban advances one parent per transaction. Re-running the source
// skips the already invalid children and cannot restore their stock twice.
func ApplyDelivery(ctx context.Context, tx *sql.Tx, kind string, source int64) (more bool, err error) {
	if kind == "checkout" {
		return false, consumeCheckout(ctx, tx, source)
	}
	schema, err := accountSchema(kind)
	if err != nil {
		return false, err
	}
	var account int64
	if err = tx.QueryRowContext(ctx, "SELECT user_id FROM "+schema+".outbox WHERE id=? AND event_type='account.banned'", source).Scan(&account); err != nil {
		return false, err
	}
	scope := "o.buyer_id=? AND o.buyer_epoch<?"
	if kind == "seller" {
		scope = "s.seller_id=? AND s.seller_epoch<?"
	}
	var id, child int64
	err = tx.QueryRowContext(ctx, `SELECT o.id,s.id FROM orders o JOIN seller_orders s ON s.order_id=o.id
 WHERE ((o.status='pending' AND s.status='pending') OR
 (o.paid_at IS NOT NULL AND s.status IN ('paid','shipped'))) AND `+scope+" ORDER BY o.id LIMIT 1", account, source).Scan(&id, &child)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	o, err := lockOrder(ctx, tx, id)
	if err != nil {
		return false, err
	}
	// Never silently reprice a partially affected unpaid order. Another
	// action may have closed it while this worker waited on the parent.
	if o.status == "pending" {
		return true, cancelPending(ctx, tx, o)
	}
	if !o.paid {
		return true, nil
	}
	if kind == "buyer" {
		child = 0
	}
	if err = restore(ctx, tx, id, child); err != nil {
		return false, err
	}
	if _, err = tx.ExecContext(ctx, `UPDATE seller_orders SET status='invalid',invalid_at=NOW(6)
 WHERE order_id=? AND (?=0 OR id=?) AND status IN ('paid','shipped')`, id, child, child); err != nil {
		return false, err
	}
	return true, refresh(ctx, tx, id)
}
