package auth

import (
	"context"
	"crypto/rand"
	"errors"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

func TestRejectInvalidSessionsBeforeDatabase(t *testing.T) {
	key := make([]byte, 32)
	rand.Read(key)
	sessions := Sessions{Key: key}
	for _, mode := range []string{"expired", "missing-expiration", "wrong-audience", "wrong-issuer", "wrong-algorithm"} {
		t.Run(mode, func(t *testing.T) {
			c := claims{Role: "buyer", RegisteredClaims: jwt.RegisteredClaims{Subject: "1", Issuer: issuer, Audience: jwt.ClaimStrings{audience}, ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Minute))}}
			method := jwt.SigningMethodHS256
			switch mode {
			case "expired":
				c.ExpiresAt = jwt.NewNumericDate(time.Now().Add(-time.Minute))
			case "missing-expiration":
				c.ExpiresAt = nil
			case "wrong-audience":
				c.Audience = jwt.ClaimStrings{"another"}
			case "wrong-issuer":
				c.Issuer = "another"
			case "wrong-algorithm":
				method = jwt.SigningMethodHS512
			}
			raw, err := jwt.NewWithClaims(method, c).SignedString(key)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = sessions.Authenticate(context.Background(), raw); !errors.Is(err, ErrInvalid) {
				t.Fatal("token was not rejected")
			}
		})
	}
}
