package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"

	"github.com/gin-gonic/gin"
)

type queuedPayload struct {
	Input checkout `json:"checkout"`
	Epoch int64    `json:"buyer_epoch"`
}
type accepted struct {
	ID int64 `json:"request_id"`
}

var cartChanged = errors.New("cart_changed")
var queueFull = errors.New("queue_full")

func (m *market) enqueue(r request) (any, error) { return m.submit(r, true) }

func (m *market) receipt(r request) (any, error) {
	var state, reason string
	var order sql.NullInt64
	if err := m.db.QueryRowContext(r.ctx, "SELECT state,order_id,COALESCE(payload->>'$.rejection','') FROM order_requests WHERE id=? AND buyer_id=?", r.id, r.actor.ID).Scan(&state, &order, &reason); err != nil {
		return nil, err
	}
	out := gin.H{"request_id": r.id, "state": state}
	if reason != "" {
		out["reason"] = reason
	}
	if order.Valid {
		out["order_id"] = order.Int64
	}
	return out, nil
}

// The admission row serializes capacity checks. Existing receipts replay
// even when new work is refused. A committed request always has a delivery.
func schedule(r request, tx *sql.Tx, req int64, capacity int, in checkout) error {
	var existing int
	if err := tx.QueryRowContext(r.ctx, "SELECT COUNT(*) FROM deliveries WHERE kind='checkout' AND source_id=?", req).Scan(&existing); err != nil {
		return err
	}
	if existing != 0 {
		return nil
	}
	var n int
	if err := tx.QueryRowContext(r.ctx, "SELECT COUNT(*) FROM order_requests WHERE state='queued'").Scan(&n); err != nil {
		return err
	}
	if n > capacity {
		return queueFull
	}
	be, err := epoch(r.ctx, tx, "buyer", r.actor.ID)
	if err != nil {
		return err
	}
	version, err := lockCart(r.ctx, tx, r.actor.ID)
	if err != nil {
		return err
	}
	if in.CartVersion != nil && version != *in.CartVersion {
		return cartChanged
	}
	if err = verifySelection(r.ctx, tx, r.actor.ID, in); err != nil {
		return err
	}
	// Store the actual revision even for clients that only sent line quotes.
	in.CartVersion = &version
	body, _ := json.Marshal(queuedPayload{in, be})
	if _, err = tx.ExecContext(r.ctx, "UPDATE order_requests SET payload=? WHERE id=?", string(body), req); err != nil {
		return err
	}
	_, err = tx.ExecContext(r.ctx, "INSERT INTO deliveries(kind,source_id) VALUES('checkout',?)", req)
	return err
}

func consumeCheckout(ctx context.Context, tx *sql.Tx, id int64) error {
	var buyer int64
	var raw []byte
	var state string
	if err := tx.QueryRowContext(ctx, "SELECT buyer_id,payload,state FROM order_requests WHERE id=? FOR UPDATE", id).Scan(&buyer, &raw, &state); err != nil {
		return err
	}
	if state != "queued" {
		return nil
	}
	var p queuedPayload
	if err := json.Unmarshal(raw, &p); err != nil {
		return err
	}
	if err := p.Input.normalize(); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "SAVEPOINT before_checkout"); err != nil {
		return err
	}
	// A legacy receipt without a version cannot safely consume a live cart.
	err := cartChanged
	if p.Input.CartVersion != nil {
		err = checkEpoch(ctx, tx, "buyer", buyer, p.Epoch)
	}
	if err == nil {
		_, err = createOrder(ctx, tx, buyer, p.Input, id)
	}
	if errors.Is(err, cartChanged) || errors.Is(err, conflict) || errors.Is(err, sql.ErrNoRows) {
		reason := "checkout_conflict"
		if errors.Is(err, cartChanged) {
			reason = "cart_changed"
		}
		if _, err = tx.ExecContext(ctx, "ROLLBACK TO SAVEPOINT before_checkout"); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE order_requests SET state='rejected',payload=JSON_SET(payload,'$.rejection',?) WHERE id=?", reason, id)
	}
	return err
}
