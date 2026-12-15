package auth

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"math/big"
	"net/mail"
	"regexp"
	"strings"
	"time"

	"github.com/go-sql-driver/mysql"
	"github.com/redis/go-redis/v9"
	"golang.org/x/crypto/bcrypt"
)

type Service struct {
	Databases map[string]*sql.DB
	Redis     *redis.Client
	CodeKey   []byte
	Send      func(string, string, string) error
}

var ErrInvalid = errors.New("invalid request")
var ErrLimited = errors.New("request limit reached")
var domainLabel = regexp.MustCompile("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")

func Email(raw string) (string, error) {
	email := strings.ToLower(strings.TrimSpace(raw))
	if len(email) > 254 || strings.ContainsAny(email, "\r\n\"") {
		return "", ErrInvalid
	}
	for _, c := range email {
		if c < 33 || c > 126 {
			return "", ErrInvalid
		}
	}
	parsed, err := mail.ParseAddress(email)
	if err != nil || parsed.Address != email {
		return "", ErrInvalid
	}
	local, domain, _ := strings.Cut(email, "@")
	labels := strings.Split(domain, ".")
	if len(local) > 64 || len(labels) < 2 {
		return "", ErrInvalid
	}
	for _, label := range labels {
		if !domainLabel.MatchString(label) {
			return "", ErrInvalid
		}
	}
	return email, nil
}

func ValidPassword(password string) bool { return len(password) >= 8 && len(password) <= 72 }

func (s *Service) digest(value string) string {
	mac := hmac.New(sha256.New, s.CodeKey)
	mac.Write([]byte(value))
	return hex.EncodeToString(mac.Sum(nil))
}

var increment = redis.NewScript(`
local count = redis.call('INCR', KEYS[1])
if count == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return count`)

func (s *Service) limit(ctx context.Context, key string, max int, seconds int) error {
	count, err := increment.Run(ctx, s.Redis, []string{key}, seconds).Int()
	if err != nil {
		return err
	}
	if count > max {
		return ErrLimited
	}
	return nil
}

// Both counters run before looking up an account.
func (s *Service) Allow(ctx context.Context, role, action, email, ip string) error {
	prefix := "mall:" + role + ":" + action + ":"
	if err := s.limit(ctx, prefix+"ip:"+s.digest(ip), 60, 60); err != nil {
		return err
	}
	if action == "codes" {
		return s.limit(ctx, prefix+s.digest(email), 1, 60)
	}
	return s.limit(ctx, prefix+s.digest(email), 10, 300)
}

func (s *Service) codeKey(role, email string) string {
	return "mall:" + role + ":verify:" + s.digest(email)
}

func (s *Service) SendCode(ctx context.Context, role, email string) error {
	n, err := rand.Int(rand.Reader, big.NewInt(1000000))
	if err != nil {
		return err
	}
	code := fmt.Sprintf("%06d", n.Int64())
	key := s.codeKey(role, email)
	pipe := s.Redis.TxPipeline()
	pipe.HSet(ctx, key, "digest", s.digest(key+":"+code), "left", 5)
	pipe.Expire(ctx, key, 5*time.Minute)
	if _, err = pipe.Exec(ctx); err != nil {
		return err
	}
	if err = s.Send(email, "Mall "+role+" verification", code); err != nil {
		s.Redis.Del(ctx, key)
		return err
	}
	return nil
}

var consume = redis.NewScript(`
local digest = redis.call('HGET', KEYS[1], 'digest')
if not digest then return 0 end
if digest == ARGV[1] then redis.call('DEL',KEYS[1]); return 1 end
if redis.call('HINCRBY',KEYS[1],'left',-1) <= 0 then redis.call('DEL',KEYS[1]) end
return 0`)

func (s *Service) Register(ctx context.Context, role, email, password, code, invite string) error {
	db := s.Databases[role]
	if db == nil || !ValidPassword(password) {
		return ErrInvalid
	}
	key := s.codeKey(role, email)
	accepted, err := consume.Run(ctx, s.Redis, []string{key}, s.digest(key+":"+code)).Int()
	if err != nil {
		return err
	}
	if accepted != 1 {
		return ErrInvalid
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	result, err := tx.ExecContext(ctx, "INSERT INTO users(email,password_hash) VALUES (?,?)", email, hash)
	if err != nil {
		var duplicate *mysql.MySQLError
		if errors.As(err, &duplicate) && duplicate.Number == 1062 {
			return ErrInvalid
		}
		return err
	}
	if role == "admin" {
		id, err := result.LastInsertId()
		if err != nil {
			return err
		}
		digest := sha256.Sum256([]byte(invite))
		updated, err := tx.ExecContext(ctx, `UPDATE invites SET used_by=?,used_at=UTC_TIMESTAMP()
    WHERE digest=? AND used_by IS NULL AND expires_at>UTC_TIMESTAMP()
    AND (bound_email IS NULL OR bound_email=?)`, id, digest[:], email)
		if err != nil {
			return err
		}
		count, err := updated.RowsAffected()
		if err != nil {
			return err
		}
		if count != 1 {
			return ErrInvalid
		}
	}
	return tx.Commit()
}
