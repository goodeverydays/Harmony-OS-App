package httpapi

import (
	"database/sql"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
)

func (m *market) engagementRoutes(b *gin.RouterGroup) {
	b.PUT("/favorites/:id", endpoint(m.mark))
	b.DELETE("/favorites/:id", endpoint(m.unmark))
	b.GET("/favorites", endpoint(m.collection))
	b.POST("/recent/:id", endpoint(m.viewed))
	b.GET("/recent", endpoint(m.collection))
	b.GET("/products/:id/similar", endpoint(m.similar))
	b.GET("/products/:id/reviews", endpoint(m.reviews))
	b.POST("/products/:id/reviews", endpoint(m.review))
}

func available(r request, tx *sql.Tx) error {
	var id int64
	return tx.QueryRowContext(r.ctx, "SELECT p.id"+visible+" AND p.id=? FOR SHARE", r.id).Scan(&id)
}
func (m *market) mark(r request) (any, error) {
	return nil, m.write(r, func(tx *sql.Tx) error {
		if err := available(r, tx); err != nil {
			return err
		}
		_, err := tx.ExecContext(r.ctx, "INSERT INTO favorites(buyer_id,product_id) VALUES(?,?) ON DUPLICATE KEY UPDATE product_id=product_id", r.actor.ID, r.id)
		return err
	})
}
func (m *market) unmark(r request) (any, error) {
	return nil, m.write(r, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(r.ctx, "DELETE FROM favorites WHERE buyer_id=? AND product_id=?", r.actor.ID, r.id)
		return err
	})
}

func (m *market) viewed(r request) (any, error) {
	return nil, m.write(r, func(tx *sql.Tx) error {
		// Serialize per buyer without advancing the cart revision.
		if _, err := lockCart(r.ctx, tx, r.actor.ID); err != nil {
			return err
		}
		if err := available(r, tx); err != nil {
			return err
		}
		if _, err := tx.ExecContext(r.ctx, "DELETE FROM recent_views WHERE buyer_id=? AND product_id=?", r.actor.ID, r.id); err != nil {
			return err
		}
		if _, err := tx.ExecContext(r.ctx, "INSERT INTO recent_views(buyer_id,product_id) VALUES(?,?)", r.actor.ID, r.id); err != nil {
			return err
		}
		_, err := tx.ExecContext(r.ctx, `DELETE FROM recent_views WHERE buyer_id=? AND id <
 (SELECT MIN(id) FROM (SELECT id FROM recent_views WHERE buyer_id=? ORDER BY id DESC LIMIT 6) latest)`, r.actor.ID, r.actor.ID)
		return err
	})
}

func (m *market) productList(r request, query string, args ...any) (any, error) {
	rows, err := m.db.QueryContext(r.ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []product{}
	for rows.Next() {
		var p product
		if err = p.scan(rows); err != nil {
			return nil, err
		}
		items = append(items, p)
	}
	return items, rows.Err()
}

func (m *market) collection(r request) (any, error) {
	table, order := "favorites", "p.id"
	if strings.HasSuffix(r.FullPath(), "/recent") {
		table, order = "recent_views", "c.id"
	}
	query := "SELECT " + fields + " FROM " + table + ` c JOIN products p ON p.id=c.product_id
 JOIN seller_auth.users s ON s.id=p.seller_id WHERE c.buyer_id=? AND s.status='active' AND p.status='listed'`
	var before int64 = 1<<63 - 1
	if v := r.Query("before"); v != "" {
		id, err := parseID(v)
		if err != nil {
			return nil, err
		}
		before = id
	}
	return m.productList(r, query+" AND p.id<? ORDER BY "+order+" DESC LIMIT 50", r.actor.ID, before)
}

// Restrict the candidate set before pagination so the nearest price can
// come from any catalog page. Equal distances are ordered by product ID.
func (m *market) similar(r request) (any, error) {
	return m.productList(r, "SELECT "+fields+` FROM products p JOIN seller_auth.users s ON s.id=p.seller_id
 JOIN products src ON src.id=? AND src.category=p.category
 JOIN seller_auth.users owner ON owner.id=src.seller_id
 WHERE p.id<>src.id AND p.status='listed' AND src.status='listed' AND s.status='active' AND owner.status='active'
 ORDER BY ABS(p.price_cents-src.price_cents),p.id LIMIT 6`, r.id)
}

type feedback struct {
	Rating  int       `json:"rating"`
	Comment string    `json:"comment"`
	Created time.Time `json:"created_at"`
}

const eligible = ` FROM orders o JOIN seller_orders s ON o.id=s.order_id
 JOIN order_items i ON i.seller_order_id=s.id
 WHERE o.buyer_id=? AND i.product_id=? AND s.status='completed' AND o.paid_at IS NOT NULL`

func (m *market) review(r request) (any, error) {
	var in struct {
		Child   int64  `json:"seller_order_id"`
		Rating  int    `json:"rating"`
		Comment string `json:"comment"`
	}
	if r.read(&in) != nil || in.Child < 1 || in.Rating < 1 || in.Rating > 5 || !validText(in.Comment, 500) || contact.MatchString(in.Comment) {
		return nil, invalid
	}
	return nil, m.write(r, func(tx *sql.Tx) error {
		var child int64
		if err := tx.QueryRowContext(r.ctx, "SELECT s.id"+eligible+" AND s.id=? FOR SHARE", r.actor.ID, r.id, in.Child).Scan(&child); err != nil {
			return err
		}
		_, err := tx.ExecContext(r.ctx, "INSERT INTO reviews(seller_order_id,product_id,rating,comment) VALUES(?,?,?,?)", child, r.id, in.Rating, strings.TrimSpace(in.Comment))
		return err
	})
}

func (m *market) reviews(r request) (any, error) {
	var child int64
	var favorite bool
	err := m.db.QueryRowContext(r.ctx, `SELECT EXISTS(SELECT 1 FROM favorites WHERE buyer_id=? AND product_id=?),COALESCE((SELECT s.id`+eligible+`
 AND NOT EXISTS(SELECT 1 FROM reviews rev WHERE rev.seller_order_id=s.id AND rev.product_id=i.product_id)
 ORDER BY s.id DESC LIMIT 1),0)`, r.actor.ID, r.id, r.actor.ID, r.id).Scan(&favorite, &child)
	if err != nil {
		return nil, err
	}
	order := "created_at DESC,seller_order_id DESC"
	if r.Query("sort") == "rating" {
		order = "rating DESC," + order
	}
	rows, err := m.db.QueryContext(r.ctx, `SELECT rating,comment,created_at FROM reviews WHERE product_id=? ORDER BY `+order+" LIMIT 50", r.id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	results := []feedback{}
	for rows.Next() {
		var f feedback
		if err = rows.Scan(&f.Rating, &f.Comment, &f.Created); err != nil {
			return nil, err
		}
		results = append(results, f)
	}
	return gin.H{"favorite": favorite, "eligible_id": child, "reviews": results}, rows.Err()
}
