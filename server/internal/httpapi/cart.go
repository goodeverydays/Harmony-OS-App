package httpapi

import (
	"context"
	"database/sql"

	"github.com/gin-gonic/gin"
)

func (m *market) cartRoutes(buyer *gin.RouterGroup) {
	buyer.GET("/cart", endpoint(m.cart))
	buyer.PUT("/cart/:id", endpoint(m.setItem))
	buyer.POST("/cart/batch", endpoint(m.batch))
	buyer.DELETE("/cart/:id", endpoint(m.removeItem))
}

type cartItem struct {
	ProductID int64  `json:"product_id"`
	SellerID  int64  `json:"seller_id"`
	Name      string `json:"name"`
	Quantity  int    `json:"quantity"`
	Selected  bool   `json:"selected"`
	Available bool   `json:"available"`
	Price     int64  `json:"price_cents"`
	Stock     int    `json:"stock"`
}

func (m *market) cart(r request) (any, error) {
	// The revision and lines must come from the same snapshot.
	tx, err := m.db.BeginTx(r.ctx, &sql.TxOptions{ReadOnly: true, Isolation: sql.LevelRepeatableRead})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	var version int64
	if err = tx.QueryRowContext(r.ctx, "SELECT COALESCE((SELECT revision FROM cart_versions WHERE buyer_id=?),0)", r.actor.ID).Scan(&version); err != nil {
		return nil, err
	}
	rows, err := tx.QueryContext(r.ctx, `SELECT p.id,p.seller_id,p.name,c.quantity,c.selected,
 p.status='listed' AND s.status='active',p.price_cents,p.stock
 FROM carts c JOIN products p ON c.product_id=p.id JOIN seller_auth.users s ON s.id=p.seller_id
 WHERE c.buyer_id=? ORDER BY p.seller_id,p.id`, r.actor.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []cartItem{}
	var total int64
	count := 0
	ready := true
	for rows.Next() {
		var i cartItem
		if err = rows.Scan(&i.ProductID, &i.SellerID, &i.Name, &i.Quantity, &i.Selected, &i.Available, &i.Price, &i.Stock); err != nil {
			return nil, err
		}
		if !i.Available {
			i.Name = "商品不可用"
			i.Stock = 0
			i.Price = 0
		}
		i.Available = i.Available && i.Stock >= i.Quantity
		if i.Selected {
			count += i.Quantity
			ready = ready && i.Available
			if i.Available {
				total += i.Price * int64(i.Quantity)
			}
		}
		items = append(items, i)
	}
	return gin.H{"cart_version": version, "items": items, "selected_count": count, "total_cents": total, "can_checkout": ready && count > 0}, rows.Err()
}

func (m *market) setItem(r request) (any, error) {
	var in struct {
		Quantity *int  `json:"quantity"`
		Selected *bool `json:"selected"`
	}
	if r.read(&in) != nil || (in.Quantity == nil && in.Selected == nil) {
		return nil, invalid
	}
	if in.Quantity != nil && (*in.Quantity < 1 || *in.Quantity > 999) {
		return nil, invalid
	}
	err := m.editCart(r, func(tx *sql.Tx) error {
		var stock int
		if in.Quantity != nil || *in.Selected {
			if err := tx.QueryRowContext(r.ctx, "SELECT p.stock"+visible+" AND p.id=? FOR SHARE", r.id).Scan(&stock); err != nil {
				return err
			}
			if in.Quantity != nil && *in.Quantity > stock {
				return conflict
			}
		}
		if in.Quantity == nil {
			var quantity int
			if err := tx.QueryRowContext(r.ctx, "SELECT quantity FROM carts WHERE buyer_id=? AND product_id=? FOR UPDATE", r.actor.ID, r.id).Scan(&quantity); err != nil {
				return err
			}
			if *in.Selected && quantity > stock {
				return conflict
			}
			_, err := tx.ExecContext(r.ctx, "UPDATE carts SET selected=? WHERE buyer_id=? AND product_id=?", *in.Selected, r.actor.ID, r.id)
			return err
		}
		// Absolute quantities make retries safe. Preserve selection on edits.
		_, err := tx.ExecContext(r.ctx, `INSERT INTO carts(buyer_id,product_id,quantity,selected) VALUES(?,?,?,COALESCE(?,TRUE))
    ON DUPLICATE KEY UPDATE quantity=?,selected=COALESCE(?,selected)`, r.actor.ID, r.id, *in.Quantity, in.Selected, *in.Quantity, in.Selected)
		return err
	})
	return nil, err
}

func (m *market) removeItem(r request) (any, error) {
	return nil, m.editCart(r, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(r.ctx, "DELETE FROM carts WHERE buyer_id=? AND product_id=?", r.actor.ID, r.id)
		return err
	})
}

func (m *market) batch(r request) (any, error) {
	var in struct {
		Action  string `json:"action"`
		Version *int64 `json:"cart_version"`
	}
	if r.read(&in) != nil {
		return nil, invalid
	}
	return nil, m.editCart(r, func(tx *sql.Tx) error {
		// Refuse stale bulk edits after another session changed the selection.
		if in.Version != nil {
			var version int64
			if err := tx.QueryRowContext(r.ctx, "SELECT revision FROM cart_versions WHERE buyer_id=? FOR UPDATE", r.actor.ID).Scan(&version); err != nil {
				return err
			}
			if *in.Version != version {
				return cartChanged
			}
		}
		switch in.Action {
		case "clear_selection":
			_, err := tx.ExecContext(r.ctx, "UPDATE carts SET selected=0 WHERE buyer_id=?", r.actor.ID)
			return err
		case "select_all":
			_, err := tx.ExecContext(r.ctx, `UPDATE carts c JOIN products p ON p.id=c.product_id
    JOIN seller_auth.users s ON s.id=p.seller_id
    SET c.selected=(p.status='listed' AND s.status='active' AND p.stock>=c.quantity)
    WHERE c.buyer_id=?`, r.actor.ID)
			return err
		case "delete_selected":
			res, err := tx.ExecContext(r.ctx, "DELETE FROM carts WHERE buyer_id=? AND selected=1", r.actor.ID)
			if err != nil {
				return err
			}
			n, err := res.RowsAffected()
			if err == nil && n == 0 {
				return conflict
			}
			return err
		default:
			return invalid
		}
	})
}

// Lock before touching lines or products, including when no cart existed.
// All successful edit commands advance the revision, even a write that
// restores the old values. Failed edits roll back the revision too.
func lockCart(ctx context.Context, tx *sql.Tx, buyer int64) (int64, error) {
	if _, err := tx.ExecContext(ctx, "INSERT INTO cart_versions(buyer_id) VALUES(?) ON DUPLICATE KEY UPDATE revision=revision", buyer); err != nil {
		return 0, err
	}
	var v int64
	err := tx.QueryRowContext(ctx, "SELECT revision FROM cart_versions WHERE buyer_id=? FOR UPDATE", buyer).Scan(&v)
	return v, err
}

func advanceCart(ctx context.Context, tx *sql.Tx, buyer int64) error {
	_, err := tx.ExecContext(ctx, "UPDATE cart_versions SET revision=revision+1 WHERE buyer_id=?", buyer)
	return err
}

func (m *market) editCart(r request, edit func(*sql.Tx) error) error {
	return m.write(r, func(tx *sql.Tx) error {
		if _, err := lockCart(r.ctx, tx, r.actor.ID); err != nil {
			return err
		}
		if err := edit(tx); err != nil {
			return err
		}
		return advanceCart(r.ctx, tx, r.actor.ID)
	})
}
