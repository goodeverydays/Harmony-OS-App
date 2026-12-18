package httpapi

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
	"github.com/redis/go-redis/v9"
)

type publicGuideDB struct {
	stale    atomic.Bool
	rechecks atomic.Int32
	badSQL   atomic.Int32
}
type publicGuideRows struct{ data []product }

type publicGuideSessionRow struct{ sent bool }

func (*publicGuideSessionRow) Columns() []string { return []string{"email", "status"} }
func (*publicGuideSessionRow) Close() error      { return nil }
func (r *publicGuideSessionRow) Next(out []driver.Value) error {
	if r.sent {
		return io.EOF
	}
	r.sent = true
	out[0], out[1] = "synthetic@example.test", "active"
	return nil
}

func (d *publicGuideDB) Connect(context.Context) (driver.Conn, error) { return d, nil }
func (d *publicGuideDB) Driver() driver.Driver                        { return d }
func (d *publicGuideDB) Open(string) (driver.Conn, error)             { return d, nil }
func (d *publicGuideDB) Close() error                                 { return nil }
func (d *publicGuideDB) Prepare(string) (driver.Stmt, error) {
	return nil, errors.New("unexpected fixture prepare")
}
func (d *publicGuideDB) Begin() (driver.Tx, error) {
	return nil, errors.New("unexpected fixture transaction")
}
func (d *publicGuideDB) QueryContext(_ context.Context, q string, args []driver.NamedValue) (driver.Rows, error) {
	if strings.Contains(q, "FROM sessions s JOIN users u") {
		return &publicGuideSessionRow{}, nil
	}
	if !strings.Contains(q, "p.status='listed' AND s.status='active' AND p.stock>0 AND p.category=? AND p.price_cents<=?") ||
		len(args) < 2 || args[1].Value != int64(8024) {
		d.badSQL.Add(1)
		return nil, errors.New("hard scope changed")
	}
	onlyID := strings.Contains(q, "p.id IN (")
	if onlyID {
		d.rechecks.Add(1)
	}
	isLexical := strings.Contains(q, "AND (LOCATE(?,LOWER(p.name))>0")
	row := publicGuideRows{}
	for _, p := range []product{
		{ID: 1, Seller: 3, Name: "刻度尺", Description: "可测量，带刻度", Category: "合成量具", Price: 8024, Stock: 2, Status: "listed", Revision: 4},
		{ID: 2, Seller: 3, Name: "刻度尺高价款", Category: "合成量具", Price: 8025, Stock: 2, Status: "listed"},
		{ID: 3, Seller: 3, Name: "刻度尺无货款", Category: "合成量具", Price: 1900, Stock: 0, Status: "listed"},
		{ID: 4, Seller: 3, Name: "刻度尺已停售", Category: "合成量具", Price: 2100, Stock: 2, Status: "offline"},
		{ID: 5, Seller: 3, Name: "电子屏", Description: "用于展示", Category: "合成量具", Price: 2020, Stock: 2, Status: "listed", Revision: 5},
	} {
		if d.stale.Load() && p.ID == 1 {
			p.Price++
			p.Stock--
			p.Revision++
		}
		if p.Category != args[0].Value || p.Stock <= 0 || p.Price > 8024 || p.Status != "listed" {
			continue
		}
		if isLexical && p.ID != 1 {
			continue
		}
		if onlyID {
			found := false
			for _, v := range args[2:] {
				if id, ok := v.Value.(int64); ok && id == p.ID {
					found = true
				}
			}
			if !found {
				continue
			}
		}
		row.data = append(row.data, p)
	}
	return &row, nil
}
func (r *publicGuideRows) Close() error      { return nil }
func (r *publicGuideRows) Columns() []string { return strings.Split(fields, ",") }
func (r *publicGuideRows) Next(out []driver.Value) error {
	if len(r.data) == 0 {
		return io.EOF
	}
	p := r.data[0]
	r.data = r.data[1:]
	copy(out, []driver.Value{p.ID, p.Seller, p.Name, p.Category, p.Description, p.Price, int64(p.Stock), p.Status, p.Revision})
	return nil
}

type publicGuideRate struct{ allow bool }

func (g publicGuideRate) DialHook(redis.DialHook) redis.DialHook {
	return func(context.Context, string, string) (net.Conn, error) {
		return nil, errors.New("offline fixture blocks Redis network")
	}
}
func (g publicGuideRate) ProcessHook(redis.ProcessHook) redis.ProcessHook {
	return func(_ context.Context, cmd redis.Cmder) error {
		if b, ok := cmd.(*redis.BoolCmd); ok && cmd.Name() == "set" {
			b.SetVal(g.allow)
			return nil
		}
		return errors.New("unexpected rate fixture command")
	}
}
func (g publicGuideRate) ProcessPipelineHook(redis.ProcessPipelineHook) redis.ProcessPipelineHook {
	return func(context.Context, []redis.Cmder) error { return errors.New("unexpected Redis pipeline") }
}

func TestGuidePublicBuyerStateWithoutSyntheticTrace(t *testing.T) {
	gin.SetMode(gin.TestMode)
	t.Setenv("GUIDE_IDENTIFY_TRACE_BUYER_ID", "")
	t.Setenv("GUIDE_IDENTIFY_SYNTHETIC_TRACE_KEY", "")
	key := []byte(strings.Repeat("d", 32))
	for _, c := range []struct {
		name, role, mode, state                            string
		semantic, missing, privacy, filtersOnly, bad, rate bool
		http, calls, picks, retry                          int
	}{
		{"model_real_match", "buyer", "semantic", "ai_matches", true, false, false, false, false, false, 200, 1, 1, 0},
		{"model_real_empty", "buyer", "semantic", "ai_no_match", true, false, false, false, false, false, 200, 1, 0, 0},
		{"model_evidence_uncertain", "buyer", "semantic", "ai_insufficient_evidence", true, false, false, false, false, false, 200, 1, 0, 0},
		{"model_forged_ineligible_id", "buyer", "rules", "ai_unavailable", true, false, false, false, false, false, 200, 1, 1, 0},
		{"model_fresh_recheck_removed", "buyer", "semantic", "ai_insufficient_evidence", true, false, false, false, false, false, 200, 1, 0, 0},
		{"model_timeout_legacy_rule_rows", "buyer", "rules", "ai_unavailable", true, false, false, false, false, false, 200, 1, 1, 0},
		{"model_network_legacy_rule_rows", "buyer", "rules", "ai_unavailable", true, false, false, false, false, false, 200, 1, 1, 0},
		{"model_429_legacy_rule_rows", "buyer", "rules", "ai_unavailable", true, false, false, false, false, false, 200, 1, 1, 19},
		{"model_429_without_valid_wait", "buyer", "rules", "ai_unavailable", true, false, false, false, false, false, 200, 1, 1, 0},
		{"buyer_local_rate_guard", "buyer", "rules", "ai_unavailable", true, false, false, false, false, true, 200, 0, 1, 10},
		{"catalogue_has_no_safe_candidate", "buyer", "rules", "ai_insufficient_evidence", true, false, false, false, false, false, 200, 0, 0, 0},
		{"model_not_configured", "buyer", "rules", "ai_unavailable", true, true, false, false, false, false, 200, 0, 1, 0},
		{"explicit_rules", "buyer", "rules", "rules_selected", false, false, false, false, false, false, 200, 0, 1, 0},
		{"legacy_omitted_semantic", "buyer", "rules", "ai_unavailable", false, false, false, false, false, false, 200, 0, 1, 0},
		{"legacy_null_semantic", "buyer", "rules", "ai_unavailable", false, false, false, false, false, false, 200, 0, 1, 0},
		{"invalid_semantic_type", "buyer", "", "", false, false, false, false, false, false, 400, 0, 0, 0},
		{"private_not_sent", "buyer", "rules", "ai_insufficient_evidence", true, false, true, false, false, false, 200, 0, 1, 0},
		{"only_filters_not_sent_by_ai", "buyer", "rules", "ai_insufficient_evidence", true, false, false, true, false, false, 200, 0, -1, 0},
		{"bad_request", "buyer", "", "", true, false, false, false, true, false, 400, 0, 0, 0},
		{"seller_forbidden", "seller", "", "", true, false, false, false, false, false, 403, 0, 0, 0},
		{"unauthenticated", "", "", "", true, false, false, false, false, false, 401, 0, 0, 0},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := &publicGuideDB{}
			db := sql.OpenDB(f)
			defer db.Close()
			count := atomic.Int32{}
			srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				count.Add(1)
				payload, e := io.ReadAll(r.Body)
				if e != nil {
					t.Error("missing synthetic provider body")
				}
				for _, forbidden := range []string{"private-fixture@example.test", "刻度尺高价款", "刻度尺无货款", "刻度尺已停售"} {
					if strings.Contains(string(payload), forbidden) {
						t.Errorf("restricted data reached model")
					}
				}
				body := `{"items":[{"id":1,"relation":"match"}]}`
				switch c.name {
				case "model_real_empty":
					body = `{"items":[]}`
				case "model_evidence_uncertain":
					body = `{"items":[{"id":1,"relation":"uncertain"}]}`
				case "model_forged_ineligible_id":
					body = `{"items":[{"id":2,"relation":"match"}]}`
				case "model_fresh_recheck_removed":
					f.stale.Store(true)
				case "model_timeout_legacy_rule_rows":
					<-r.Context().Done()
					return
				case "model_network_legacy_rule_rows":
					conn, _, e := w.(http.Hijacker).Hijack()
					if e != nil {
						t.Error("loopback hijack")
						return
					}
					conn.Close()
					return
				case "model_429_legacy_rule_rows":
					w.Header().Set("Retry-After", "19")
					w.WriteHeader(429)
					return
				case "model_429_without_valid_wait":
					w.Header().Set("Retry-After", "99999999")
					w.WriteHeader(429)
					return
				}
				// Use the actual JSON envelope, not fmt %q (Go string escapes may
				// differ from JSON for control bytes).
				json.NewEncoder(w).Encode(map[string]any{"choices": []any{map[string]any{"finish_reason": "stop", "message": map[string]string{"content": body}}}})
			}))
			defer srv.Close()
			cache := redis.NewClient(&redis.Options{Addr: "127.0.0.1:1", MaxRetries: -1})
			defer cache.Close()
			cache.AddHook(publicGuideRate{allow: !c.rate})
			m := &market{db: db, cache: cache, readers: make(chan struct{}, 1)}
			if !c.missing {
				m.guideIdentifier = &guideIdentifier{endpoint: srv.URL, model: "synthetic", key: "private-provider-key", client: srv.Client(),
					slots: make(chan struct{}, 1), singleEvidence: true, roleEvidence: true, functionEvidence: true}
			}
			a := api{sessions: &auth.Sessions{Key: key, Accounts: &auth.Service{Databases: map[string]*sql.DB{"buyer": db, "seller": db}}}}
			router := gin.New()
			m.routes(router.Group("/api/v1"), a)
			in := guideInput{Query: "刻度尺", Category: "合成量具", Budget: "80.24", Semantic: c.semantic}
			if c.privacy {
				in.Query += "，不考虑private-fixture@example.test"
			}
			if c.filtersOnly {
				in.Query = ""
			}
			if c.name == "catalogue_has_no_safe_candidate" {
				in.Category = "空合成分类"
			}
			if c.bad {
				in.Budget = "80.254"
			}
			data, _ := json.Marshal(in)
			switch c.name {
			case "legacy_omitted_semantic":
				data = []byte(strings.Replace(string(data), "\"semantic\":false,", "", 1))
			case "legacy_null_semantic":
				data = []byte(strings.Replace(string(data), "\"semantic\":false", "\"semantic\":null", 1))
			case "invalid_semantic_type":
				data = []byte(strings.Replace(string(data), "\"semantic\":false", "\"semantic\":\"false\"", 1))
			}
			req := httptest.NewRequest(http.MethodPost, "http://127.0.0.1/api/v1/buyer/guide", strings.NewReader(string(data)))
			req.Header.Set("Content-Type", "application/json")
			ctx, cancel := context.WithTimeout(req.Context(), 1950*time.Millisecond)
			defer cancel()
			req = req.WithContext(ctx)
			if c.role != "" {
				claim := jwt.MapClaims{"sub": "2874", "jti": strings.Repeat("a", 32), "exp": time.Now().Add(time.Minute).Unix(), "iss": "mall-auth", "aud": "mall-api", "role": c.role}
				token, e := jwt.NewWithClaims(jwt.SigningMethodHS256, claim).SignedString(key)
				if e != nil {
					t.Fatal(e)
				}
				req.Header.Set("Authorization", "Bearer "+token)
			}
			w := httptest.NewRecorder()
			router.ServeHTTP(w, req)
			var out struct {
				State    string `json:"guide_state"`
				Retry    int    `json:"retry_after_seconds"`
				Products []product
				Filters  guideFilters
				Mode     string
				Error    string
				Trace    *guideEvidenceTrace `json:"guide_trace"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
				t.Fatal(err)
			}
			if w.Code != c.http || out.Mode != c.mode || out.State != c.state || out.Retry != c.retry ||
				int(count.Load()) != c.calls || (c.picks >= 0 && len(out.Products) != c.picks) || out.Trace != nil || f.badSQL.Load() != 0 {
				t.Fatalf("unexpected fixture state: HTTP=%d result=%+v calls=%d bytes=%s", w.Code, out, count.Load(), w.Body.String())
			}
			if c.http == 200 && out.Filters.MaxCents != 8024 {
				t.Fatal("changed upper bound")
			}
			if (c.name == "model_fresh_recheck_removed" || c.name == "model_timeout_legacy_rule_rows") && f.rechecks.Load() != 1 {
				t.Fatal("skipped authoritative refresh")
			}
			for _, p := range out.Products {
				if p.Price > 8024 || p.Stock <= 0 || p.Status != "listed" || p.Category != in.Category {
					t.Fatal("scope was widened")
				}
			}
			for _, x := range []string{"single_deadline", "single_http_429", "guide_trace", "private-provider-key", "private-fixture@example.test"} {
				if strings.Contains(w.Body.String(), x) {
					t.Fatal(fmt.Sprintf("unexpected private field class: %s", x))
				}
			}
		})
	}
}
