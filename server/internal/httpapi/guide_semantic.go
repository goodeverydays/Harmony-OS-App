package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

var semanticFailure = errors.New("semantic guide unavailable")
var collectionPattern = regexp.MustCompile("^[A-Za-z0-9_-]{1,64}$")

type semanticGuide struct {
	provider, embeddingKey, model, database, vectorKey, collection string
	dimensions                                                     int
	client                                                         *http.Client
	ready                                                          atomic.Bool
	slots                                                          chan struct{}
}

func guideURL(raw string, allowHTTP bool) bool {
	u, e := url.Parse(raw)
	return e == nil && u.Hostname() != "" && (u.Scheme == "https" || (allowHTTP && u.Scheme == "http")) &&
		u.User == nil && !u.ForceQuery && u.RawQuery == "" && !strings.Contains(raw, "#")
}
func semanticFromEnv() *semanticGuide {
	// Opting into Qdrant recall must not silently activate legacy vector-only
	// rankings if the chat selector is disabled or misconfigured.
	if os.Getenv("GUIDE_AI_ENABLED") != "true" || os.Getenv("GUIDE_IDENTIFY_QDRANT_ENABLED") == "true" {
		return nil
	}
	return configuredGuideSemantic(os.Getenv("GUIDE_QDRANT_COLLECTION"))
}

func configuredGuideSemantic(collection string) *semanticGuide {
	dim, e := strconv.Atoi(os.Getenv("GUIDE_EMBEDDING_DIMENSIONS"))
	s := &semanticGuide{
		provider: strings.TrimRight(os.Getenv("GUIDE_API_BASE"), "/"), embeddingKey: os.Getenv("GUIDE_API_KEY"),
		model: os.Getenv("GUIDE_EMBEDDING_MODEL"), database: strings.TrimRight(os.Getenv("GUIDE_QDRANT_URL"), "/"),
		vectorKey: os.Getenv("GUIDE_QDRANT_API_KEY"), collection: collection, dimensions: dim,
		client: &http.Client{Timeout: 2500 * time.Millisecond, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
		slots:  make(chan struct{}, 2),
	}
	if e != nil || dim < 8 || dim > 3072 || s.embeddingKey == "" || s.model == "" ||
		!guideURL(s.provider, false) || !guideURL(s.database, s.vectorKey == "") || !collectionPattern.MatchString(s.collection) {
		return nil
	}
	return s
}

func (s *semanticGuide) call(ctx context.Context, method, path string, api bool, body, out any) (int, error) {
	return s.callObserved(ctx, method, path, api, body, out, nil, "")
}

func (s *semanticGuide) callObserved(ctx context.Context, method, path string, api bool, body, out any, trace *guideEvidenceTrace, phase string) (status int, callErr error) {
	ctx, finish := guideObserveUpstream(ctx, trace, phase)
	var observedTransport error
	if finish != nil {
		defer func() {
			if observedTransport != nil {
				finish(status, observedTransport)
			} else {
				finish(status, callErr)
			}
		}()
	}
	var raw []byte
	if body != nil {
		var e error
		raw, e = json.Marshal(body)
		if e != nil {
			return 0, semanticFailure
		}
	}
	base := s.database
	if api {
		base = s.provider
	}
	req, e := http.NewRequestWithContext(ctx, method, base+path, bytes.NewReader(raw))
	if e != nil {
		return 0, semanticFailure
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if api {
		req.Header.Set("Authorization", "Bearer "+s.embeddingKey)
	} else if s.vectorKey != "" {
		req.Header.Set("api-key", s.vectorKey)
	}
	resp, e := s.client.Do(req)
	if e != nil {
		observedTransport = e
		return 0, semanticFailure
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return resp.StatusCode, semanticFailure
	}
	if out != nil {
		// A decoded first value is not an HTTP EOF. Finish the bounded response
		// before accepting it, so partial chunked bodies cannot pass and a valid
		// HTTP/1.1 response leaves the connection eligible for reuse.
		const maxJSON = 8 << 20
		bounded := &io.LimitedReader{R: resp.Body, N: maxJSON + 1}
		d := json.NewDecoder(bounded)
		if err := d.Decode(out); err != nil {
			observedTransport = err
			return resp.StatusCode, semanticFailure
		}
		if _, err := d.Token(); err != io.EOF || bounded.N == 0 {
			if err != nil && err != io.EOF {
				observedTransport = err
			}
			return resp.StatusCode, semanticFailure
		}
		if err := ctx.Err(); err != nil {
			observedTransport = err
			return resp.StatusCode, semanticFailure
		}
	}
	return resp.StatusCode, nil
}

func (s *semanticGuide) embed(ctx context.Context, inputs []string) ([][]float64, error) {
	return s.embedObserved(ctx, inputs, nil)
}

func (s *semanticGuide) embedObserved(ctx context.Context, inputs []string, trace *guideEvidenceTrace) ([][]float64, error) {
	var result struct {
		Data []struct {
			Index     int
			Embedding []float64
		}
	}
	_, e := s.callObserved(ctx, "POST", "/embeddings", true, map[string]any{"model": s.model, "input": inputs}, &result, trace, "bge_request")
	if e != nil || len(result.Data) != len(inputs) {
		return nil, semanticFailure
	}
	out := make([][]float64, len(inputs))
	for _, v := range result.Data {
		if v.Index < 0 || v.Index >= len(out) || out[v.Index] != nil || len(v.Embedding) != s.dimensions {
			return nil, semanticFailure
		}
		norm := 0.0
		for _, x := range v.Embedding {
			norm += x * x
		}
		if math.IsNaN(norm) || math.IsInf(norm, 0) || norm == 0 {
			return nil, semanticFailure
		}
		out[v.Index] = v.Embedding
	}
	return out, nil
}

type guidePoint struct {
	ID      int64             `json:"id"`
	Vector  []float64         `json:"vector,omitempty"`
	Payload map[string]string `json:"payload"`
	Score   float64           `json:"score,omitempty"`
}

func trimRunes(s string, max int) string {
	rr := []rune(s)
	if len(rr) > max {
		return string(rr[:max])
	}
	return s
}
func (s *semanticGuide) pointSignature(p product) string {
	raw := fmt.Sprintf("%s:%s:%d:%d:%s:%s:%s", s.provider, s.model, s.dimensions, p.Revision, p.Name, p.Category, p.Description)
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

// Only catalog candidates already authorized by MySQL enter this reranker.
// Stable product IDs and content fingerprints allow reuse without trusting old vectors.
func (s *semanticGuide) rank(ctx context.Context, text string, products []product) ([]product, error) {
	if len(products) == 0 {
		return nil, semanticFailure
	}
	route := "/collections/" + s.collection
	if !s.ready.Load() {
		status, e := s.call(ctx, "GET", route, false, nil, nil)
		if status == 404 {
			status, e = s.call(ctx, "PUT", route, false, map[string]any{"vectors": map[string]any{"size": s.dimensions, "distance": "Cosine"}}, nil)
			if status == 409 {
				_, e = s.call(ctx, "GET", route, false, nil, nil)
			}
		}
		if e != nil {
			return nil, e
		}
		s.ready.Store(true)
	}
	ids := make([]int64, 0, len(products))
	byID := map[int64]product{}
	signatures := map[int64]string{}
	for _, p := range products {
		ids = append(ids, p.ID)
		byID[p.ID] = p
		signatures[p.ID] = s.pointSignature(p)
	}
	var saved struct{ Result []guidePoint }
	status, e := s.call(ctx, "POST", route+"/points", false, map[string]any{"ids": ids, "with_payload": true, "with_vector": false}, &saved)
	if status == 404 {
		s.ready.Store(false)
	}
	if e != nil {
		return nil, e
	}
	valid := map[int64]bool{}
	for _, p := range saved.Result {
		if sig := signatures[p.ID]; sig != "" && p.Payload["signature"] == sig {
			valid[p.ID] = true
		}
	}
	inputs := []string{text}
	pending := []guidePoint{}
	for _, p := range products {
		if !valid[p.ID] {
			inputs = append(inputs, p.Name+" / "+p.Category+" / "+trimRunes(p.Description, 220))
			pending = append(pending, guidePoint{ID: p.ID, Payload: map[string]string{"signature": signatures[p.ID]}})
		}
	}
	vectors, e := s.embed(ctx, inputs)
	if e != nil {
		return nil, e
	}
	if len(pending) > 0 {
		for i := range pending {
			pending[i].Vector = vectors[i+1]
		}
		if _, e = s.call(ctx, "PUT", route+"/points?wait=true", false, map[string]any{"points": pending}, nil); e != nil {
			return nil, e
		}
	}
	var matches struct{ Result struct{ Points []guidePoint } }
	args := map[string]any{"query": vectors[0], "limit": 8, "score_threshold": 0.25, "with_payload": true, "with_vector": false,
		"filter": map[string]any{"must": []any{map[string]any{"has_id": ids}}}}
	if _, e = s.call(ctx, "POST", route+"/points/query", false, args, &matches); e != nil {
		return nil, e
	}
	out := []product{}
	for _, hit := range matches.Result.Points {
		if p, ok := byID[hit.ID]; ok && hit.Payload["signature"] == signatures[hit.ID] {
			out = append(out, p)
			delete(byID, hit.ID)
		}
	}
	return out, nil
}
