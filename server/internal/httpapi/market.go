package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"github.com/go-sql-driver/mysql"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
	"github.com/redis/go-redis/v9"
	"golang.org/x/sync/singleflight"
)

type market struct {
	guideSemantic   *semanticGuide
	guideIdentifier *guideIdentifier
	guideRecall     *semanticGuide
	db, admin       *sql.DB
	cache           *redis.Client
	loads           singleflight.Group
	readers         chan struct{}
}

type request struct {
	*gin.Context
	ctx   context.Context
	actor auth.Identity
	id    int64
}

var (
	invalid     = errors.New("invalid_input")
	conflict    = errors.New("state_conflict")
	unavailable = errors.New("unavailable")
)

func parseID(value string) (int64, error) {
	id, err := strconv.ParseInt(value, 10, 64)
	if err != nil || id <= 0 {
		return 0, invalid
	}
	return id, nil
}

func (r request) read(body any) error {
	d := json.NewDecoder(http.MaxBytesReader(r.Writer, r.Request.Body, 16384))
	d.DisallowUnknownFields()
	if r.ContentType() != "application/json" || d.Decode(body) != nil || d.Decode(new(any)) != io.EOF {
		return invalid
	}
	return nil
}

func validText(s string, max int) bool {
	return strings.TrimSpace(s) != "" && utf8.RuneCountInString(s) <= max
}

func endpoint(handler func(request) (any, error)) gin.HandlerFunc {
	return endpointWithin(handler, 5*time.Second)
}

func endpointWithin(handler func(request) (any, error), timeout time.Duration) gin.HandlerFunc {
	return func(c *gin.Context) {
		ctx, cancel := context.WithTimeout(c.Request.Context(), timeout)
		defer cancel()
		r := request{Context: c, ctx: ctx}
		if value, ok := c.Get("identity"); ok {
			r.actor = value.(auth.Identity)
		}
		var err error
		if param := c.Param("id"); param != "" {
			r.id, err = parseID(param)
		}
		var data any
		if err == nil {
			data, err = handler(r)
		}
		var dbErr *mysql.MySQLError
		switch {
		case err == nil:
			if _, ok := data.(accepted); ok {
				c.JSON(202, data)
			} else if data == nil {
				c.Status(204)
			} else {
				c.JSON(200, data)
			}
		case errors.Is(err, cartChanged):
			c.JSON(409, gin.H{"error": "cart_changed"})
		case errors.Is(err, recheckout):
			c.JSON(409, gin.H{"error": "recheckout_required"})
		case errors.Is(err, queueFull):
			c.JSON(429, gin.H{"error": "queue_full"})
		case errors.Is(err, auth.ErrLimited):
			c.JSON(429, gin.H{"error": "rate_limited"})
		case errors.Is(err, invalid):
			body := gin.H{"error": "invalid_input"}
			var synthetic guideSyntheticInvalid
			if errors.As(err, &synthetic) {
				body["guide_trace"] = synthetic.trace
			}
			c.JSON(400, body)
		case errors.Is(err, sql.ErrNoRows):
			c.JSON(404, gin.H{"error": "not_found"})
		case errors.Is(err, auth.ErrInvalid):
			c.JSON(401, gin.H{"error": "inactive"})
		case errors.Is(err, conflict) || (errors.As(err, &dbErr) && dbErr.Number == 1062):
			c.JSON(409, gin.H{"error": "state_conflict"})
		default:
			c.JSON(503, gin.H{"error": "unavailable"})
		}
	}
}

// Lock the authoritative account row until the write commits. Only the
// authenticated role chooses the connection and the fixed schema identifier.
func (m *market) write(r request, work func(*sql.Tx) error) error {
	db := m.db
	var table string
	switch r.actor.Role {
	case "buyer":
		table = "buyer_auth.users"
	case "seller":
		table = "seller_auth.users"
	case "admin":
		table = "admin_auth.users"
		db = m.admin
	default:
		return auth.ErrInvalid
	}
	tx, err := db.BeginTx(r.ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var status string
	if err = tx.QueryRowContext(r.ctx, "SELECT status FROM "+table+" WHERE id=? FOR SHARE", r.actor.ID).Scan(&status); err != nil {
		return err
	}
	if status != "active" {
		return auth.ErrInvalid
	}
	if err = work(tx); err != nil {
		return err
	}
	return tx.Commit()
}

func (m *market) routes(v *gin.RouterGroup, a api) {
	v.GET("/products", endpoint(m.products))
	v.GET("/products/:id", endpoint(m.detail))
	seller := v.Group("/seller/products", a.require("seller"))
	seller.GET("", endpoint(m.products))
	seller.POST("", endpoint(m.saveProduct))
	seller.PUT("/:id", endpoint(m.saveProduct))
	seller.POST("/:id/list", endpoint(m.transition("listed")))
	seller.POST("/:id/unlist", endpoint(m.transition("offline")))
	buyer := v.Group("/buyer", a.require("buyer"))
	buyer.POST("/guide", m.guideEndpoint())
	m.cartRoutes(buyer)
	m.engagementRoutes(buyer)
	buyer.POST("/order-requests", endpoint(m.enqueue))
	buyer.GET("/order-requests/:id", endpoint(m.receipt))
	buyer.POST("/orders", endpoint(m.checkout))
	buyer.POST("/orders/:id/pay", endpoint(m.pay))
	buyer.POST("/orders/:id/cancel", endpoint(m.cancel))
	buyer.POST("/orders/:id/seller-orders/:child/receive", endpoint(m.receive))
	v.POST("/seller/orders/:id/ship", a.require("seller"), endpoint(m.ship))
	m.addressRoutes(buyer)
	admin := v.Group("/admin", a.require("admin"))
	m.reviewRoutes(admin)
	admin.GET("/orders/:id", endpoint(m.orderSummary))
	for _, g := range []*gin.RouterGroup{buyer, v.Group("/seller", a.require("seller"))} {
		g.GET("/orders", endpoint(m.orders))
		g.GET("/orders/:id", endpoint(m.orderDetail))
	}
	m.moderationRoutes(admin)
}
