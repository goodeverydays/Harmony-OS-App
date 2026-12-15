package httpapi

import (
	"database/sql"
	"regexp"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
)

func (m *market) reviewRoutes(admin *gin.RouterGroup) {
	admin.GET("/accounts/:role/:id", endpoint(m.accountSummary))
	admin.GET("/products/:id", endpoint(m.productSummary))
	admin.GET("/audit", endpoint(m.auditTrail))
}

func accountSchema(role string) (string, error) {
	switch role {
	case "buyer":
		return "buyer_auth", nil
	case "seller":
		return "seller_auth", nil
	default:
		return "", invalid
	}
}

func audit(tx *sql.Tx, r request, action, target, reason string) error {
	_, err := tx.ExecContext(r.ctx, `INSERT INTO commerce.admin_audit(admin_id,action,target_type,target_id,reason)
 VALUES(?,?,?,?,?)`, r.actor.ID, action, target, r.id, reason)
	return err
}

// Review endpoints only expose fixed projections. Record the lookup before
// releasing the result, so a failed audit insert also fails the request.
func (m *market) accountSummary(r request) (any, error) {
	role := r.Param("role")
	schema, err := accountSchema(role)
	if err != nil {
		return nil, err
	}
	var masked, status string
	err = m.write(r, func(tx *sql.Tx) error {
		if err := tx.QueryRowContext(r.ctx, "SELECT masked_email,status FROM "+schema+".account_summary WHERE id=?", r.id).Scan(&masked, &status); err != nil {
			return err
		}
		return audit(tx, r, "view_account", role, "账号状态审核")
	})
	return gin.H{"id": r.id, "role": role, "masked_email": masked, "status": status}, err
}

func (m *market) productSummary(r request) (any, error) {
	var seller, price, stock int64
	var status string
	err := m.write(r, func(tx *sql.Tx) error {
		if err := tx.QueryRowContext(r.ctx, `SELECT seller_id,status,price_cents,stock FROM commerce.products WHERE id=?`, r.id).Scan(&seller, &status, &price, &stock); err != nil {
			return err
		}
		return audit(tx, r, "view_product", "product", "商品状态审核")
	})
	return gin.H{"id": r.id, "seller_id": seller, "status": status, "price_cents": price, "stock": stock}, err
}

type auditRecord struct {
	ID      int64     `json:"id"`
	Actor   int64     `json:"admin_id"`
	Action  string    `json:"action"`
	Reason  string    `json:"reason"`
	Created time.Time `json:"created_at"`
}

var contact = regexp.MustCompile(`[^\s@]+@[^\s@]+|[0-9][0-9 ()+-]{6,}[0-9]`)

func (m *market) auditTrail(r request) (any, error) {
	kind := r.Query("target")
	if kind != "order" && kind != "product" && kind != "buyer" && kind != "seller" {
		return nil, invalid
	}
	id, err := parseID(r.Query("id"))
	if err != nil {
		return nil, err
	}
	r.id = id
	list := []auditRecord{}
	err = m.write(r, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(r.ctx, `SELECT id,admin_id,action,reason,created_at FROM commerce.admin_audit
    WHERE target_type=? AND target_id=? ORDER BY id DESC LIMIT 50`, kind, id)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var record auditRecord
			if err = rows.Scan(&record.ID, &record.Actor, &record.Action, &record.Reason, &record.Created); err != nil {
				return err
			}
			record.Reason = contact.ReplaceAllString(strings.TrimSpace(record.Reason), "***")
			list = append(list, record)
		}
		if err = rows.Err(); err != nil {
			return err
		}
		return audit(tx, r, "view_audit", kind, "操作记录复核")
	})
	return gin.H{"target": kind, "id": id, "records": list}, err
}
