package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
)

type credentials struct {
	Email    string `json:"email"`
	Password string `json:"password"`
	Code     string `json:"code"`
	Invite   string `json:"invite"`
}

func fail(c *gin.Context, err error, status int) {
	switch {
	case errors.Is(err, auth.ErrInvalid):
		c.AbortWithStatusJSON(status, gin.H{"error": "invalid_credentials"})
	case errors.Is(err, auth.ErrLimited):
		c.AbortWithStatusJSON(429, gin.H{"error": "rate_limited"})
	default:
		c.AbortWithStatusJSON(503, gin.H{"error": "unavailable"})
	}
}

type api struct{ sessions *auth.Sessions }

func Router(sessions *auth.Sessions, db *sql.DB) *gin.Engine {
	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.SetTrustedProxies(nil)
	r.Use(func(c *gin.Context) {
		c.Header("Cache-Control", "no-store")
		defer func() {
			if recover() != nil {
				c.AbortWithStatus(500)
			}
		}()
		c.Next()
	})
	r.GET("/readyz", func(c *gin.Context) {
		ctx, cancel := context.WithTimeout(c.Request.Context(), time.Second)
		defer cancel()
		if sessions.Accounts.Redis.Ping(ctx).Err() != nil || db.PingContext(ctx) != nil {
			c.Status(503)
			return
		}
		for _, store := range sessions.Accounts.Databases {
			if store.PingContext(ctx) != nil {
				c.Status(503)
				return
			}
		}
		c.Status(204)
	})
	a := api{sessions}
	v := r.Group("/api/v1")
	for role := range sessions.Accounts.Databases {
		for _, action := range []string{"codes", "register", "login"} {
			v.POST("/auth/"+role+"/"+action, a.handle(role, action))
		}
		v.GET("/"+role+"/me", a.require(role), me)
	}
	v.GET("/me", a.require(""), me)
	v.POST("/logout", a.require(""), func(c *gin.Context) {
		if err := sessions.Logout(c.Request.Context(), c.MustGet("identity").(auth.Identity)); err != nil {
			fail(c, err, 401)
			return
		}
		c.Status(204)
	})
	store := market{guideSemantic: semanticFromEnv(), guideIdentifier: guideIdentifierFromEnv(), guideRecall: guideRecallFromEnv(), db: db, admin: sessions.Accounts.Databases["admin"], cache: sessions.Accounts.Redis, readers: make(chan struct{}, 8)}
	store.routes(v, a)
	return r
}

func (a api) handle(role, action string) gin.HandlerFunc {
	return func(c *gin.Context) {
		var body credentials
		decoder := json.NewDecoder(http.MaxBytesReader(c.Writer, c.Request.Body, 4096))
		decoder.DisallowUnknownFields()
		if c.ContentType() != "application/json" || decoder.Decode(&body) != nil || decoder.Decode(new(any)) != io.EOF {
			fail(c, auth.ErrInvalid, 400)
			return
		}
		email, err := auth.Email(body.Email)
		if err != nil {
			fail(c, err, 400)
			return
		}
		ctx := c.Request.Context()
		service := a.sessions.Accounts
		if err = service.Allow(ctx, role, action, email, c.ClientIP()); err != nil {
			fail(c, err, 400)
			return
		}
		switch action {
		case "codes":
			if err = service.SendCode(ctx, role, email); err != nil {
				fail(c, err, 400)
				return
			}
			c.Status(202)
		case "register":
			if err = service.Register(ctx, role, email, body.Password, body.Code, body.Invite); err != nil {
				fail(c, err, 400)
				return
			}
			c.Status(201)
		case "login":
			token, err := a.sessions.Login(ctx, role, email, body.Password)
			if err != nil {
				fail(c, err, 401)
				return
			}
			c.JSON(200, gin.H{"access_token": token, "role": role, "expires_in": int(auth.Lifetime.Seconds())})
		}
	}
}

func (a api) require(role string) gin.HandlerFunc {
	return func(c *gin.Context) {
		raw, ok := strings.CutPrefix(c.GetHeader("Authorization"), "Bearer ")
		if !ok {
			fail(c, auth.ErrInvalid, 401)
			return
		}
		who, err := a.sessions.Authenticate(c.Request.Context(), raw)
		if err != nil {
			fail(c, err, 401)
			return
		}
		if role != "" && who.Role != role {
			c.AbortWithStatusJSON(403, gin.H{"error": "forbidden"})
			return
		}
		c.Set("identity", who)
		c.Next()
	}
}

func me(c *gin.Context) { c.JSON(200, c.MustGet("identity")) }
