package httpapi

import (
	"database/sql"
	"github.com/gin-gonic/gin"
	"time"
)

func (m *market) orders(r request) (any, error) {
	var before int64 = 1<<63 - 1
	var err error
	if v := r.Query("before"); v != "" {
		if before, err = parseID(v); err != nil {
			return nil, err
		}
	}
	query := "SELECT id,total_cents,status,created_at FROM orders WHERE buyer_id=? AND id<? ORDER BY id DESC LIMIT 30"
	if r.actor.Role == "seller" {
		query = `SELECT s.id,s.total_cents,s.status,o.created_at FROM seller_orders s JOIN orders o ON s.order_id=o.id
 WHERE s.seller_id=? AND s.id<? ORDER BY s.id DESC LIMIT 30`
	}
	rows, err := m.db.QueryContext(r.ctx, query, r.actor.ID, before)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []gin.H{}
	for rows.Next() {
		var id, total int64
		var status string
		var created time.Time
		if err = rows.Scan(&id, &total, &status, &created); err != nil {
			return nil, err
		}
		out = append(out, gin.H{"id": id, "total_cents": total, "status": status, "created_at": created})
	}
	return out, rows.Err()
}

func timeline(created time.Time, times ...sql.NullTime) []gin.H {
	out := []gin.H{{"event": "created", "at": created}}
	for i, name := range []string{"paid", "shipped", "completed", "invalid", "cancelled"} {
		if times[i].Valid {
			out = append(out, gin.H{"event": name, "at": times[i].Time})
		}
	}
	return out
}

func (m *market) orderDetail(r request) (any, error) {
	var out gin.H
	err := m.write(r, func(tx *sql.Tx) error {
		seller := r.actor.Role == "seller"
		scope := "o.id=? AND o.buyer_id=?"
		if seller {
			scope = "s.id=? AND s.seller_id=?"
		}
		rows, err := tx.QueryContext(r.ctx, `SELECT o.total_cents,o.status,o.created_at,o.expires_at,o.paid_at,o.cancelled_at,
 o.recipient,o.phone,o.address,s.id,s.seller_id,s.total_cents,s.status,s.tracking,s.shipped_at,s.received_at,s.invalid_at,
 i.product_id,i.name,i.price_cents,i.quantity
 FROM orders o JOIN seller_orders s ON o.id=s.order_id JOIN order_items i ON s.id=i.seller_order_id
 WHERE `+scope+" ORDER BY s.id,i.product_id", r.id, r.actor.ID)
		if err != nil {
			return err
		}
		defer rows.Close()
		var stores []gin.H
		var last int64
		var store gin.H
		for rows.Next() {
			var total, id, sid, subtotal, pid, price int64
			var qty int
			var status, recipient, phone, address, state, name string
			var created, expires time.Time
			var tracking sql.NullString
			var paid, cancelled, shipped, received, void sql.NullTime
			if err = rows.Scan(&total, &status, &created, &expires, &paid, &cancelled, &recipient, &phone, &address, &id, &sid, &subtotal, &state, &tracking, &shipped, &received, &void, &pid, &name, &price, &qty); err != nil {
				return err
			}
			destination := gin.H{"recipient": recipient, "phone": phone, "detail": address}
			if last != id {
				last = id
				store = gin.H{"id": id, "seller_id": sid, "total_cents": subtotal, "status": state, "items": []gin.H{}, "timeline": timeline(created, paid, shipped, received, void, cancelled)}
				if tracking.Valid {
					store["tracking"] = tracking.String
				}
				if seller {
					out = store
					if state == "paid" || state == "shipped" {
						out["address"] = destination
					}
				} else {
					stores = append(stores, store)
					out = gin.H{"id": r.id, "status": status, "total_cents": total, "expires_at": expires, "address": destination, "seller_orders": stores}
				}
			}
			store["items"] = append(store["items"].([]gin.H), gin.H{"product_id": pid, "name": name, "price_cents": price, "quantity": qty})
		}
		if err = rows.Err(); err != nil {
			return err
		}
		if out == nil {
			return sql.ErrNoRows
		}
		return nil
	})
	return out, err
}

func (m *market) orderSummary(r request) (any, error) {
	var buyer, total int64
	var status string
	var created time.Time
	stores := []gin.H{}
	err := m.write(r, func(tx *sql.Tx) error {
		if err := tx.QueryRowContext(r.ctx, "SELECT buyer_id,total_cents,status,created_at FROM commerce.orders WHERE id=?", r.id).Scan(&buyer, &total, &status, &created); err != nil {
			return err
		}
		rows, err := tx.QueryContext(r.ctx, "SELECT id,seller_id,total_cents,status FROM commerce.seller_orders WHERE order_id=? ORDER BY id", r.id)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var child, seller, amount int64
			var state string
			if err = rows.Scan(&child, &seller, &amount, &state); err != nil {
				return err
			}
			stores = append(stores, gin.H{"id": child, "seller_id": seller, "total_cents": amount, "status": state})
		}
		if err = rows.Err(); err != nil {
			return err
		}
		return audit(tx, r, "view_order", "order", "订单审核")
	})
	return gin.H{"id": r.id, "buyer_id": buyer, "total_cents": total, "status": status, "created_at": created, "seller_orders": stores}, err
}
