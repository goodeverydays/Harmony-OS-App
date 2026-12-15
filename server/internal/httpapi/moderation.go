package httpapi

import (
	"database/sql"
	"strings"

	"github.com/gin-gonic/gin"
)

func (m *market) moderationRoutes(admin *gin.RouterGroup) {
	admin.POST("/accounts/:role/:id/ban", endpoint(m.accountChange("ban", "banned")))
	admin.POST("/accounts/:role/:id/unban", endpoint(m.accountChange("unban", "active")))
	admin.POST("/products/:id/takedown", endpoint(m.takedown))
}

func reasonFor(r request) (string, error) {
	var in struct {
		Reason string `json:"reason"`
	}
	if r.read(&in) != nil || !validText(in.Reason, 200) || contact.MatchString(in.Reason) {
		return "", invalid
	}
	return strings.TrimSpace(in.Reason), nil
}

func (m *market) accountChange(action, next string) func(request) (any, error) {
	return func(r request) (any, error) {
		role := r.Param("role")
		schema, err := accountSchema(role)
		if err != nil {
			return nil, err
		}
		reason, err := reasonFor(r)
		if err != nil {
			return nil, err
		}
		return nil, m.write(r, func(tx *sql.Tx) error {
			var current string
			if err := tx.QueryRowContext(r.ctx, "SELECT status FROM "+schema+".users WHERE id=? FOR UPDATE", r.id).Scan(&current); err != nil {
				return err
			}
			if current == next {
				return audit(tx, r, action+"_noop", role, reason)
			}
			// InnoDB triggers revoke old sessions and append the ban event within
			// this transaction. Audit failure rolls all three effects back.
			if _, err := tx.ExecContext(r.ctx, "UPDATE "+schema+".users SET status=? WHERE id=?", next, r.id); err != nil {
				return err
			}
			return audit(tx, r, action, role, reason)
		})
	}
}

func (m *market) takedown(r request) (any, error) {
	reason, err := reasonFor(r)
	if err != nil {
		return nil, err
	}
	err = m.write(r, func(tx *sql.Tx) error {
		var current string
		if err := tx.QueryRowContext(r.ctx, "SELECT status FROM commerce.products WHERE id=? FOR UPDATE", r.id).Scan(&current); err != nil {
			return err
		}
		if current == "blocked" {
			return audit(tx, r, "takedown_noop", "product", reason)
		}
		if _, err := tx.ExecContext(r.ctx, "UPDATE commerce.products SET status='blocked',revision=revision+1 WHERE id=?", r.id); err != nil {
			return err
		}
		return audit(tx, r, "takedown", "product", reason)
	})
	if err == nil {
		m.invalidate(r.ctx, r.id)
	}
	return nil, err
}
