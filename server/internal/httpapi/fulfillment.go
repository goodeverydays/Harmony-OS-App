package httpapi

import (
	"context"
	"database/sql"
	"strings"
)

// Serialize every writer on the parent before reading child state.
func refresh(ctx context.Context, tx *sql.Tx, id int64) error {
	_, err := tx.ExecContext(ctx, `UPDATE orders SET status=(SELECT CASE
 WHEN SUM(status='invalid')=COUNT(*) THEN 'invalid'
 WHEN SUM(status='invalid')>0 THEN 'partial_invalid'
 WHEN SUM(status='completed')=COUNT(*) THEN 'completed'
 ELSE 'processing' END FROM seller_orders WHERE order_id=?) WHERE id=?`, id, id)
	return err
}
func (m *market) ship(r request) (any, error) {
	var in struct {
		Tracking string `json:"tracking"`
	}
	if r.read(&in) != nil || !validText(in.Tracking, 100) {
		return nil, invalid
	}
	var parent int64
	// The child-to-parent mapping is immutable. Check ownership again under lock.
	if err := m.db.QueryRowContext(r.ctx, "SELECT order_id FROM seller_orders WHERE id=? AND seller_id=?", r.id, r.actor.ID).Scan(&parent); err != nil {
		return nil, err
	}
	return nil, m.fulfill(r, parent, r.id, strings.TrimSpace(in.Tracking))
}
func (m *market) receive(r request) (any, error) {
	child, err := parseID(r.Param("child"))
	if err != nil {
		return nil, err
	}
	return nil, m.fulfill(r, r.id, child, "")
}

func (m *market) fulfill(r request, parent, child int64, tracking string) error {
	return m.write(r, func(tx *sql.Tx) error {
		o, err := lockOrder(r.ctx, tx, parent)
		if err != nil {
			return err
		}
		var seller, se int64
		var status string
		if err = tx.QueryRowContext(r.ctx, "SELECT seller_id,seller_epoch,status FROM seller_orders WHERE order_id=? AND id=? FOR UPDATE", parent, child).Scan(&seller, &se, &status); err != nil {
			return err
		}
		ship := r.actor.Role == "seller"
		if (ship && seller != r.actor.ID) || (!ship && o.buyer != r.actor.ID) {
			return sql.ErrNoRows
		}
		if !o.paid || (ship && status != "paid") || (!ship && status != "shipped") {
			return conflict
		}
		if err = checkEpoch(r.ctx, tx, "buyer", o.buyer, o.epoch); err != nil {
			return err
		}
		if err = checkEpoch(r.ctx, tx, "seller", seller, se); err != nil {
			return err
		}
		if ship {
			_, err = tx.ExecContext(r.ctx, "UPDATE seller_orders SET status='shipped',tracking=?,shipped_at=NOW(6) WHERE id=?", tracking, child)
			return err
		}
		if _, err = tx.ExecContext(r.ctx, "UPDATE seller_orders SET status='completed',received_at=NOW(6) WHERE id=?", child); err != nil {
			return err
		}
		return refresh(r.ctx, tx, parent)
	})
}
