package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"regexp"
	"slices"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
)

type quote struct {
	Product  int64 `json:"product_id"`
	Quantity int   `json:"quantity"`
	Price    int64 `json:"price_cents"`
}
type checkout struct {
	CartVersion *int64  `json:"cart_version,omitempty"`
	Address     int64   `json:"address_id"`
	Items       []quote `json:"items"`
}

var keyPattern = regexp.MustCompile("^[A-Za-z0-9._:-]{1,96}$")

func (in *checkout) normalize() error {
	if (in.CartVersion != nil && *in.CartVersion < 0) || in.Address <= 0 || len(in.Items) == 0 || len(in.Items) > 50 {
		return invalid
	}
	slices.SortFunc(in.Items, func(a, b quote) int {
		if a.Product < b.Product {
			return -1
		}
		if a.Product > b.Product {
			return 1
		}
		return 0
	})
	var last int64
	for _, q := range in.Items {
		if q.Product <= last || q.Price <= 0 || q.Price > 100000000 || q.Quantity < 1 || q.Quantity > 999 {
			return invalid
		}
		last = q.Product
	}
	return nil
}

// A short burst gate smooths retries. SQL remains authoritative even if
// Redis is down or the gate expires before the transaction commits.
func (m *market) admit(r request, key string) (bool, error) {
	ctx, done := context.WithTimeout(r.ctx, 100*time.Millisecond)
	defer done()
	prefix := fmt.Sprintf("mall:checkout:%d", r.actor.ID)
	n, err := m.cache.Eval(ctx, `local n=redis.call('INCR',KEYS[1])
 if n==1 then redis.call('EXPIRE',KEYS[1],5) end
 return n`, []string{prefix}).Int()
	if err != nil {
		return false, nil
	}
	if n > 20 {
		return false, auth.ErrLimited
	}
	if ok, err := m.cache.SetNX(ctx, prefix+":"+key, "1", time.Second).Result(); err == nil && !ok {
		select {
		case <-time.After(40 * time.Millisecond):
		case <-ctx.Done():
		}
		return true, nil
	}
	return false, nil
}

func (m *market) checkout(r request) (any, error) {
	return m.submit(r, false)
}
func (m *market) submit(r request, queued bool) (any, error) {
	var in checkout
	key := r.GetHeader("Idempotency-Key")
	if !keyPattern.MatchString(key) || r.read(&in) != nil || in.normalize() != nil {
		return nil, invalid
	}
	follower, err := m.admit(r, key)
	if err != nil {
		return nil, err
	}
	payload, _ := json.Marshal(in)
	hash := sha256.Sum256(payload)
	if queued {
		hash = sha256.Sum256(append([]byte("queue:"), payload...))
	}
	var id int64
	// Most followers can replay the committed SQL receipt without a
	// write transaction. A missed gate or unfinished leader falls through.
	if follower {
		var req int64
		var saved []byte
		var old sql.NullInt64
		err = m.db.QueryRowContext(r.ctx, "SELECT id,fingerprint,order_id FROM order_requests WHERE buyer_id=? AND request_key=?", r.actor.ID, key).Scan(&req, &saved, &old)
		if err == nil {
			if !bytes.Equal(saved, hash[:]) {
				return nil, conflict
			}
			if queued {
				return accepted{req}, nil
			}
			if old.Valid {
				return gin.H{"order_id": old.Int64}, nil
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			return nil, err
		}
	}
	err = m.write(r, func(tx *sql.Tx) error {
		var capacity int
		if queued {
			if err := tx.QueryRowContext(r.ctx, "SELECT capacity FROM admission WHERE lane='checkout' FOR UPDATE").Scan(&capacity); err != nil {
				return err
			}
		}
		_, err := tx.ExecContext(r.ctx, `INSERT INTO order_requests(buyer_id,request_key,fingerprint,payload) VALUES(?,?,?,?)
 ON DUPLICATE KEY UPDATE id=id`, r.actor.ID, key, hash[:], string(payload))
		if err != nil {
			return err
		}
		var req int64
		var saved []byte
		var old sql.NullInt64
		if err = tx.QueryRowContext(r.ctx, `SELECT id,fingerprint,order_id FROM order_requests WHERE buyer_id=? AND request_key=? FOR UPDATE`, r.actor.ID, key).Scan(&req, &saved, &old); err != nil {
			return err
		}
		if !bytes.Equal(saved, hash[:]) {
			return conflict
		}
		if queued {
			id = req
			return schedule(r, tx, req, capacity, in)
		}
		if old.Valid {
			id = old.Int64
			return nil
		}
		id, err = createOrder(r.ctx, tx, r.actor.ID, in, req)
		return err
	})
	if queued {
		return accepted{id}, err
	}
	return gin.H{"order_id": id}, err
}

// Holding the account lock fences both ban and unban. Read the most
// recent committed ban even if a previous consistent read opened an older snapshot.
func epoch(ctx context.Context, tx *sql.Tx, role string, id int64) (int64, error) {
	schema, err := accountSchema(role)
	if err != nil {
		return 0, err
	}
	var status string
	if err = tx.QueryRowContext(ctx, "SELECT status FROM "+schema+".users WHERE id=? FOR SHARE", id).Scan(&status); err != nil {
		return 0, err
	}
	if status != "active" {
		return 0, conflict
	}
	var event int64
	err = tx.QueryRowContext(ctx, "SELECT id FROM "+schema+".outbox WHERE user_id=? AND event_type='account.banned' ORDER BY id DESC LIMIT 1 FOR SHARE", id).Scan(&event)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	return event, err
}

type line struct {
	quote
	name string
}
type basket struct {
	total int64
	items []line
}

func createOrder(ctx context.Context, tx *sql.Tx, buyer int64, in checkout, req int64) (int64, error) {
	be, err := epoch(ctx, tx, "buyer", buyer)
	if err != nil {
		return 0, err
	}
	version, err := lockCart(ctx, tx, buyer)
	if err != nil {
		return 0, err
	}
	if in.CartVersion != nil && version != *in.CartVersion {
		return 0, cartChanged
	}
	var recipient, phone, address string
	if err = tx.QueryRowContext(ctx, "SELECT recipient,phone,detail FROM addresses WHERE buyer_id=? AND id=? FOR SHARE", buyer, in.Address).Scan(&recipient, &phone, &address); err != nil {
		return 0, err
	}
	if err := verifySelection(ctx, tx, buyer, in); err != nil {
		return 0, err
	}
	stores := map[int64]*basket{}
	var total int64
	for _, q := range in.Items {
		var seller, price int64
		var stock int
		var name, status string
		if err = tx.QueryRowContext(ctx, "SELECT seller_id,name,price_cents,stock,status FROM products WHERE id=? FOR UPDATE", q.Product).Scan(&seller, &name, &price, &stock, &status); err != nil {
			return 0, err
		}
		if status != "listed" || price != q.Price || stock < q.Quantity {
			return 0, conflict
		}
		if _, err = tx.ExecContext(ctx, "UPDATE products SET stock=stock-?,revision=revision+1 WHERE id=?", q.Quantity, q.Product); err != nil {
			return 0, err
		}
		if stores[seller] == nil {
			stores[seller] = &basket{}
		}
		b := stores[seller]
		b.items = append(b.items, line{quote{q.Product, q.Quantity, price}, name})
		b.total += price * int64(q.Quantity)
		total += price * int64(q.Quantity)
	}
	result, err := tx.ExecContext(ctx, `INSERT INTO orders(buyer_id,buyer_epoch,total_cents,recipient,phone,address,expires_at)
 VALUES(?,?,?,?,?,?,NOW(6)+INTERVAL 15 MINUTE)`, buyer, be, total, recipient, phone, address)
	if err != nil {
		return 0, err
	}
	id, err := result.LastInsertId()
	if err != nil {
		return 0, err
	}
	for _, seller := range slices.Sorted(maps.Keys(stores)) {
		b := stores[seller]
		se, err := epoch(ctx, tx, "seller", seller)
		if err != nil {
			return 0, err
		}
		res, err := tx.ExecContext(ctx, "INSERT INTO seller_orders(order_id,seller_id,seller_epoch,total_cents) VALUES(?,?,?,?)", id, seller, se, b.total)
		if err != nil {
			return 0, err
		}
		child, err := res.LastInsertId()
		if err != nil {
			return 0, err
		}
		for _, item := range b.items {
			if _, err = tx.ExecContext(ctx, "INSERT INTO order_items(seller_order_id,product_id,name,price_cents,quantity) VALUES(?,?,?,?,?)", child, item.Product, item.name, item.Price, item.Quantity); err != nil {
				return 0, err
			}
		}
	}
	// Under READ COMMITTED a new line can appear after validation.
	for _, q := range in.Items {
		if _, err = tx.ExecContext(ctx, "DELETE FROM carts WHERE buyer_id=? AND product_id=? AND selected=1", buyer, q.Product); err != nil {
			return 0, err
		}
	}
	if err = advanceCart(ctx, tx, buyer); err != nil {
		return 0, err
	}
	_, err = tx.ExecContext(ctx, "UPDATE order_requests SET order_id=?,state='created' WHERE id=?", id, req)
	return id, err
}

// The caller holds the cart revision lock for this buyer.
func verifySelection(ctx context.Context, tx *sql.Tx, buyer int64, in checkout) error {
	rows, err := tx.QueryContext(ctx, "SELECT product_id,quantity FROM carts WHERE buyer_id=? AND selected=1 ORDER BY product_id LIMIT 51 FOR UPDATE", buyer)
	if err != nil {
		return err
	}
	defer rows.Close()
	count := 0
	for rows.Next() {
		var id int64
		var qty int
		if err = rows.Scan(&id, &qty); err != nil {
			return err
		}
		if count >= len(in.Items) || in.Items[count].Product != id || in.Items[count].Quantity != qty {
			return conflict
		}
		count++
	}
	if err = rows.Err(); err != nil {
		return err
	}
	if count != len(in.Items) {
		return conflict
	}
	return nil
}
