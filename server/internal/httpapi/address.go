package httpapi

import (
	"database/sql"
	"regexp"
	"strings"

	"github.com/gin-gonic/gin"
)

type addressInput struct {
	Recipient string `json:"recipient"`
	Phone     string `json:"phone"`
	Detail    string `json:"detail"`
	Default   bool   `json:"is_default"`
}

type address struct {
	ID int64 `json:"id"`
	addressInput
}

var phone = regexp.MustCompile("^1[0-9]{10}$")

func (m *market) addressRoutes(buyer *gin.RouterGroup) {
	buyer.GET("/addresses", endpoint(m.addresses))
	buyer.POST("/addresses", endpoint(m.changeAddress))
	buyer.PUT("/addresses/:id", endpoint(m.changeAddress))
	buyer.DELETE("/addresses/:id", endpoint(m.changeAddress))
}

func (m *market) addresses(r request) (any, error) {
	rows, err := m.db.QueryContext(r.ctx, `SELECT id,recipient,phone,detail,is_default FROM addresses
 WHERE buyer_id=? ORDER BY is_default DESC,id DESC`, r.actor.ID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	list := []address{}
	for rows.Next() {
		var a address
		if err = rows.Scan(&a.ID, &a.Recipient, &a.Phone, &a.Detail, &a.Default); err != nil {
			return nil, err
		}
		list = append(list, a)
	}
	return list, rows.Err()
}

func (m *market) changeAddress(r request) (any, error) {
	deleting := r.Request.Method == "DELETE"
	var in addressInput
	if !deleting {
		if r.read(&in) != nil {
			return nil, invalid
		}
		in.Recipient = strings.TrimSpace(in.Recipient)
		in.Detail = strings.TrimSpace(in.Detail)
		if !validText(in.Recipient, 40) || !validText(in.Detail, 200) || !phone.MatchString(in.Phone) {
			return nil, invalid
		}
	}
	id := r.id
	owner := r.actor.ID
	err := m.write(r, func(tx *sql.Tx) error {
		// Lock this buyer's address range in stable order before changing the default.
		rows, err := tx.QueryContext(r.ctx, "SELECT id FROM addresses WHERE buyer_id=? ORDER BY id FOR UPDATE", owner)
		if err != nil {
			return err
		}
		defer rows.Close()
		found := false
		for rows.Next() {
			var existing int64
			if err = rows.Scan(&existing); err != nil {
				return err
			}
			if existing == id {
				found = true
			}
		}
		if err = rows.Err(); err != nil {
			return err
		}
		if id != 0 && !found {
			return sql.ErrNoRows
		}
		if in.Default {
			if _, err = tx.ExecContext(r.ctx, "UPDATE addresses SET is_default=0 WHERE buyer_id=? AND is_default=1", owner); err != nil {
				return err
			}
		}
		switch {
		case deleting:
			_, err = tx.ExecContext(r.ctx, "DELETE FROM addresses WHERE buyer_id=? AND id=?", owner, id)
		case id == 0:
			var res sql.Result
			res, err = tx.ExecContext(r.ctx, `INSERT INTO addresses(buyer_id,recipient,phone,detail,is_default)
     VALUES(?,?,?,?,?)`, owner, in.Recipient, in.Phone, in.Detail, in.Default)
			if err == nil {
				id, err = res.LastInsertId()
			}
		default:
			_, err = tx.ExecContext(r.ctx, `UPDATE addresses SET recipient=?,phone=?,detail=?,is_default=?
    WHERE buyer_id=? AND id=?`, in.Recipient, in.Phone, in.Detail, in.Default, owner, id)
		}
		if err != nil {
			return err
		}
		// Keep an existing default or promote the oldest remaining address.
		_, err = tx.ExecContext(r.ctx, "UPDATE addresses SET is_default=1 WHERE buyer_id=? ORDER BY is_default DESC,id LIMIT 1", owner)
		return err
	})
	if deleting {
		return nil, err
	}
	return gin.H{"id": id}, err
}
