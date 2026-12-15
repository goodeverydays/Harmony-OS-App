package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
)

type product struct {
	ID          int64  `json:"id"`
	Seller      int64  `json:"seller_id"`
	Name        string `json:"name"`
	Category    string `json:"category"`
	Description string `json:"description"`
	Price       int64  `json:"price_cents"`
	Stock       int    `json:"stock"`
	Status      string `json:"status"`
	Revision    int64  `json:"revision"`
}

type listing struct {
	Name        string `json:"name"`
	Category    string `json:"category"`
	Description string `json:"description"`
	Price       int64  `json:"price_cents"`
	Stock       *int   `json:"stock"`
}

func (m *market) saveProduct(r request) (any, error) {
	var in listing
	if r.read(&in) != nil {
		return nil, invalid
	}
	in.Name = strings.TrimSpace(in.Name)
	in.Category = strings.TrimSpace(in.Category)
	if !validText(in.Name, 100) || !validText(in.Category, 40) || utf8.RuneCountInString(in.Description) > 2000 ||
		in.Price < 1 || in.Price > 100000000 || in.Stock == nil || *in.Stock < 0 || *in.Stock > 1000000 {
		return nil, invalid
	}
	id := r.id
	err := m.write(r, func(tx *sql.Tx) error {
		if id == 0 {
			res, err := tx.ExecContext(r.ctx, `INSERT INTO products(seller_id,name,category,description,price_cents,stock)
    VALUES(?,?,?,?,?,?)`, r.actor.ID, in.Name, in.Category, in.Description, in.Price, *in.Stock)
			if err != nil {
				return err
			}
			id, err = res.LastInsertId()
			return err
		}
		status, err := ownedStatus(r, tx)
		if err != nil {
			return err
		}
		if status == "blocked" {
			return conflict
		}
		// Leave room for every outstanding unshipped reservation to return.
		var reserved int
		if err = tx.QueryRowContext(r.ctx, `SELECT COALESCE(SUM(i.quantity),0) FROM order_items i
 JOIN seller_orders s ON s.id=i.seller_order_id WHERE i.product_id=? AND s.status IN ('pending','paid')`, id).Scan(&reserved); err != nil {
			return err
		}
		if reserved+*in.Stock > 1000000 {
			return conflict
		}
		_, err = tx.ExecContext(r.ctx, `UPDATE products SET name=?,category=?,description=?,price_cents=?,stock=?,revision=revision+1
   WHERE id=? AND seller_id=?`, in.Name, in.Category, in.Description, in.Price, *in.Stock, id, r.actor.ID)
		return err
	})
	if err == nil {
		m.invalidate(r.ctx, id)
	}
	return gin.H{"id": id}, err
}

func ownedStatus(r request, tx *sql.Tx) (string, error) {
	var status string
	err := tx.QueryRowContext(r.ctx, "SELECT status FROM products WHERE id=? AND seller_id=? FOR UPDATE", r.id, r.actor.ID).Scan(&status)
	return status, err
}

func (m *market) transition(next string) func(request) (any, error) {
	return func(r request) (any, error) {
		err := m.write(r, func(tx *sql.Tx) error {
			status, err := ownedStatus(r, tx)
			if err != nil {
				return err
			}
			if status == "blocked" || (next == "offline" && status != "listed") || status == next {
				return conflict
			}
			_, err = tx.ExecContext(r.ctx, "UPDATE products SET status=?,revision=revision+1 WHERE id=? AND seller_id=?", next, r.id, r.actor.ID)
			return err
		})
		if err == nil {
			m.invalidate(r.ctx, r.id)
		}
		return nil, err
	}
}

const fields = "p.id,p.seller_id,p.name,p.category,p.description,p.price_cents,p.stock,p.status,p.revision"
const visible = " FROM products p JOIN seller_auth.users s ON s.id=p.seller_id WHERE p.status='listed' AND s.status='active'"

func (p *product) scan(row interface{ Scan(...any) error }) error {
	return row.Scan(&p.ID, &p.Seller, &p.Name, &p.Category, &p.Description, &p.Price, &p.Stock, &p.Status, &p.Revision)
}

func (m *market) products(r request) (any, error) {
	q, category := strings.TrimSpace(r.Query("q")), strings.TrimSpace(r.Query("category"))
	if utf8.RuneCountInString(q) > 100 || utf8.RuneCountInString(category) > 40 {
		return nil, invalid
	}
	query := visible
	args := []any{}
	if r.actor.Role == "seller" {
		query = " FROM products p WHERE p.seller_id=?"
		args = append(args, r.actor.ID)
	}
	if q != "" {
		query += " AND (LOCATE(?,p.name)>0 OR LOCATE(?,p.description)>0)"
		args = append(args, q, q)
	}
	if category != "" {
		query += " AND p.category=?"
		args = append(args, category)
	}
	if before := r.Query("before"); before != "" {
		cursor, err := parseID(before)
		if err != nil {
			return nil, err
		}
		query += " AND p.id<?"
		args = append(args, cursor)
	}
	select {
	case m.readers <- struct{}{}:
		defer func() { <-m.readers }()
	default:
		return nil, unavailable
	}
	rows, err := m.db.QueryContext(r.ctx, "SELECT "+fields+query+" ORDER BY p.id DESC LIMIT 50", args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []product{}
	for rows.Next() {
		var p product
		if err = p.scan(rows); err != nil {
			return nil, err
		}
		result = append(result, p)
	}
	return result, rows.Err()
}

func cacheKey(id int64) string { return fmt.Sprintf("mall:product:%d", id) }

func (m *market) invalidate(ctx context.Context, id int64) {
	short, cancel := context.WithTimeout(ctx, 100*time.Millisecond)
	defer cancel()
	m.cache.Del(short, cacheKey(id))
}

func (m *market) detail(r request) (any, error) {
	key := cacheKey(r.id)
	short, cancel := context.WithTimeout(r.ctx, 100*time.Millisecond)
	cached, cacheErr := m.cache.Get(short, key).Bytes()
	cancel()
	if cacheErr == nil && string(cached) == "missing" {
		return nil, sql.ErrNoRows
	}
	// Even on a hit, a seller ban, takedown or price update must win over Redis.
	select {
	case m.readers <- struct{}{}:
	default:
		return nil, unavailable
	}
	var version int64
	var allowed bool
	err := m.db.QueryRowContext(r.ctx, `SELECT p.revision,p.status='listed' AND s.status='active'
 FROM products p JOIN seller_auth.users s ON s.id=p.seller_id WHERE p.id=?`, r.id).Scan(&version, &allowed)
	<-m.readers
	if err == sql.ErrNoRows {
		m.cacheResult(r.ctx, key, []byte("missing"), 3*time.Second)
	}
	if err != nil {
		return nil, err
	}
	if !allowed {
		return nil, sql.ErrNoRows
	}
	var p product
	if cacheErr == nil && json.Unmarshal(cached, &p) == nil && p.ID == r.id && p.Revision == version && p.Status == "listed" {
		return p, nil
	}
	value, err, _ := m.loads.Do(fmt.Sprintf("%s:%d", key, version), func() (any, error) {
		select {
		case m.readers <- struct{}{}:
			defer func() { <-m.readers }()
		default:
			return nil, unavailable
		}
		var fresh product
		err := fresh.scan(m.db.QueryRowContext(r.ctx, "SELECT "+fields+visible+" AND p.id=?", r.id))
		if err != nil {
			return nil, err
		}
		data, err := json.Marshal(fresh)
		if err == nil {
			m.cacheResult(r.ctx, key, data, time.Duration(45+rand.IntN(31))*time.Second)
		}
		return fresh, err
	})
	return value, err
}

func (m *market) cacheResult(ctx context.Context, key string, data []byte, ttl time.Duration) {
	short, cancel := context.WithTimeout(ctx, 100*time.Millisecond)
	defer cancel()
	m.cache.Set(short, key, data, ttl)
}
