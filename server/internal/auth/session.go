package auth

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"strconv"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"golang.org/x/crypto/bcrypt"
)

const Lifetime = 15 * time.Minute
const issuer = "mall-auth"
const audience = "mall-api"

type Sessions struct {
	Accounts *Service
	Key      []byte
	dummy    []byte
}

func NewSessions(s *Service, key []byte) (*Sessions, error) {
	dummy, err := bcrypt.GenerateFromPassword([]byte(rand.Text()), bcrypt.DefaultCost)
	if err != nil {
		return nil, err
	}
	return &Sessions{Accounts: s, Key: key, dummy: dummy}, nil
}

type claims struct {
	Role string
	jwt.RegisteredClaims
}

type Identity struct {
	ID      int64  `json:"id"`
	Role    string `json:"role"`
	Email   string `json:"email"`
	Status  string `json:"status"`
	Session string `json:"-"`
}

func (s *Sessions) Login(ctx context.Context, role, email, password string) (string, error) {
	db := s.Accounts.Databases[role]
	if db == nil || !ValidPassword(password) {
		return "", ErrInvalid
	}
	var id int64
	var hash []byte
	var status string
	err := db.QueryRowContext(ctx, "SELECT id,password_hash,status FROM users WHERE email=?", email).Scan(&id, &hash, &status)
	if errors.Is(err, sql.ErrNoRows) {
		hash = s.dummy
	} else if err != nil {
		return "", err
	}
	if bcrypt.CompareHashAndPassword(hash, []byte(password)) != nil || status != "active" {
		return "", ErrInvalid
	}
	nonce := make([]byte, 16)
	rand.Read(nonce)
	session := hex.EncodeToString(nonce)
	now := time.Now().UTC().Truncate(time.Second)
	expires := now.Add(Lifetime)
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims{Role: role, RegisteredClaims: jwt.RegisteredClaims{
		Issuer: issuer, Audience: jwt.ClaimStrings{audience}, Subject: strconv.FormatInt(id, 10), ID: session,
		IssuedAt: jwt.NewNumericDate(now), ExpiresAt: jwt.NewNumericDate(expires),
	}})
	signed, err := token.SignedString(s.Key)
	if err != nil {
		return "", err
	}
	result, err := db.ExecContext(ctx, `INSERT INTO sessions(id,user_id,expires_at)
 SELECT ?,id,? FROM users WHERE id=? AND status='active'`, session, expires, id)
	if err != nil {
		return "", err
	}
	n, err := result.RowsAffected()
	if err != nil {
		return "", err
	}
	if n != 1 {
		return "", ErrInvalid
	}
	return signed, nil
}

func (s *Sessions) Authenticate(ctx context.Context, raw string) (Identity, error) {
	var c claims
	token, err := jwt.ParseWithClaims(raw, &c, func(*jwt.Token) (any, error) { return s.Key, nil },
		jwt.WithValidMethods([]string{"HS256"}), jwt.WithIssuer(issuer), jwt.WithAudience(audience), jwt.WithExpirationRequired())
	if err != nil || !token.Valid {
		return Identity{}, ErrInvalid
	}
	db := s.Accounts.Databases[c.Role]
	id, err := strconv.ParseInt(c.Subject, 10, 64)
	if db == nil || err != nil || id <= 0 || len(c.ID) != 32 {
		return Identity{}, ErrInvalid
	}
	who := Identity{ID: id, Role: c.Role, Session: c.ID}
	err = db.QueryRowContext(ctx, `SELECT u.email,u.status FROM sessions s JOIN users u ON u.id=s.user_id
 WHERE s.id=? AND u.id=? AND s.revoked_at IS NULL AND s.expires_at>UTC_TIMESTAMP() AND u.status='active'`, c.ID, id).Scan(&who.Email, &who.Status)
	if errors.Is(err, sql.ErrNoRows) {
		return Identity{}, ErrInvalid
	}
	return who, err
}

func (s *Sessions) Logout(ctx context.Context, who Identity) error {
	_, err := s.Accounts.Databases[who.Role].ExecContext(ctx,
		"UPDATE sessions SET revoked_at=UTC_TIMESTAMP() WHERE id=? AND user_id=?", who.Session, who.ID)
	return err
}
