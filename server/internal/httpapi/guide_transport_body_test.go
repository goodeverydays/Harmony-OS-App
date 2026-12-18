package httpapi

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestGuideHTTPValidChunkedResponsesKeepSharedPool(t *testing.T) {
	var embeds, points, chats atomic.Int32
	closedProvider, closedQdrant := make(chan struct{}, 8), make(chan struct{}, 8)
	tlsFixture := func(handler http.Handler, closed chan struct{}) *httptest.Server {
		srv := httptest.NewUnstartedServer(handler)
		srv.Config.IdleTimeout = 750 * time.Millisecond
		srv.Config.ConnState = func(_ net.Conn, state http.ConnState) {
			if state == http.StateClosed {
				select {
				case closed <- struct{}{}:
				default:
				}
			}
		}
		srv.StartTLS()
		t.Cleanup(srv.Close)
		return srv
	}
	sendChunked := func(w http.ResponseWriter, r *http.Request, raw string) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, raw)
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
		case <-time.After(35 * time.Millisecond):
			_, _ = io.WriteString(w, " \n")
		}
	}
	provider := tlsFixture(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			t.Error("unexpected fixture method")
		}
		switch r.URL.Path {
		case "/embeddings":
			embeds.Add(1)
			sendChunked(w, r, `{"data":[{"index":0,"embedding":[1,0,0,0,0,0,0,0]}]}`)
		case "/chat/completions":
			chats.Add(1)
			sendChunked(w, r, `{"choices":[{"finish_reason":"stop","message":{"content":"{\"items\":[]}"}}]}`)
		default:
			http.NotFound(w, r)
		}
	}), closedProvider)
	qdrant := tlsFixture(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/collections/fixture/points/query" {
			t.Error("unexpected fixture query")
		}
		points.Add(1)
		sendChunked(w, r, `{"result":{"points":[{"id":10,"score":0.75}]},"time":0.001}`)
	}), closedQdrant)
	roots := x509.NewCertPool()
	roots.AddCert(provider.Certificate())
	roots.AddCert(qdrant.Certificate())
	transport := &http.Transport{
		TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12},
		IdleConnTimeout: 20 * time.Second,
	}
	t.Cleanup(transport.CloseIdleConnections)
	s := &semanticGuide{provider: provider.URL, database: qdrant.URL, dimensions: 8, collection: "fixture",
		client: &http.Client{Transport: transport, Timeout: 2500 * time.Millisecond}}
	s.ready.Store(true)
	model := &guideIdentifier{endpoint: provider.URL + "/chat/completions",
		client: &http.Client{Transport: transport, Timeout: guideIdentifyTimeout}}
	trace := &guideEvidenceTrace{}
	request := func() {
		recallCtx, stop := context.WithTimeout(context.Background(), guideRecallTimeout)
		defer stop()
		hits, err := s.recallObserved(recallCtx, "transport fixture", trace)
		if err != nil || len(hits) != 1 || hits[0].ID != 10 {
			t.Fatalf("unexpected recall: %v %v", hits, err)
		}
		choiceCtx, cancel := context.WithTimeout(context.Background(), guideIdentifyTimeout)
		defer cancel()
		body, err := model.callGuideSingle(choiceCtx, "transport fixture", []int{10}, "fixture", trace)
		if err != nil || body != `{"items":[]}` {
			t.Fatalf("unexpected selection: %s %v", body, err)
		}
	}
	request()
	request()
	// The provider host pool is shared by the two clients. The Qdrant origin has its own pool.
	wantReuse := []bool{false, false, true, true, true, true}
	for i, want := range wantReuse {
		if len(trace.Upstream) != len(wantReuse) {
			t.Fatalf("unexpected upstream count: %+v", trace.Upstream)
		}
		o := trace.Upstream[i]
		if o.Outcome != "ok" || o.Status != http.StatusOK || o.Reused == nil || *o.Reused != want {
			t.Fatalf("response did not keep expected connection %d want reuse %t: %+v", i, want, o)
		}
	}
	for _, closed := range []chan struct{}{closedProvider, closedQdrant} {
		select {
		case <-closed:
		case <-time.After(3 * time.Second):
			t.Fatal("peer idle close not observed")
		}
	}
	request()
	for i, want := range []bool{false, false, true} {
		o := trace.Upstream[6+i]
		if o.Outcome != "ok" || o.Reused == nil || *o.Reused != want {
			t.Fatalf("bad recovery after peer idle close: %+v", o)
		}
	}
	if embeds.Load() != 3 || points.Load() != 3 || chats.Load() != 3 {
		t.Fatalf("unexpected upstream request repeats; got embeddings=%d points=%d selector=%d", embeds.Load(), points.Load(), chats.Load())
	}
}

func TestGuideHTTPRejectsIncompleteOrAdditionalSemanticJSON(t *testing.T) {
	const existingLimit = 8 << 20
	for _, tc := range []struct {
		name, content string
		bytes         int
		ok            bool
	}{
		{"whitespace", "{} \n\t", 0, true},
		{"second-value", "{} {}", 0, false},
		{"garbage", "{} trailing", 0, false},
		{"truncated", "{\"message\":", 0, false},
		{"truncated-http-frame", "{}", 0, false},
		{"at-cap", "{}", existingLimit - 2, true},
		{"over-cap", "{}", existingLimit - 1, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var handled atomic.Int32
			srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				handled.Add(1)
				_, _ = io.Copy(io.Discard, r.Body)
				if tc.name == "truncated-http-frame" {
					w.Header().Set("Content-Length", "30")
				}
				_, _ = io.WriteString(w, tc.content)
				if tc.bytes > 0 {
					_, _ = io.Copy(w, strings.NewReader(strings.Repeat(" ", tc.bytes)))
				}
			}))
			defer srv.Close()
			s := &semanticGuide{database: srv.URL, client: srv.Client()}
			trace := &guideEvidenceTrace{}
			var decoded map[string]any
			ctx, cancel := context.WithTimeout(context.Background(), guideRecallTimeout)
			defer cancel()
			status, err := s.callObserved(ctx, http.MethodPost, "/fixture", false, map[string]int{"synthetic": 1}, &decoded, trace, "qdrant_points_query")
			if status != 200 || (err == nil) != tc.ok || handled.Load() != 1 || len(trace.Upstream) != 1 {
				t.Fatalf("fixture response accepted incorrectly or repeated: status=%d err=%v calls=%d trace=%+v", status, err, handled.Load(), trace.Upstream)
			}
		})
	}
}

func TestGuideHTTPContextAndStatusOnlyBehaviorWithSlowTail(t *testing.T) {
	for _, tc := range []struct {
		name      string
		status    int
		needsJSON bool
		cancel    bool
		outcome   string
	}{
		{"deadline-after-prefix", 200, true, false, "deadline"},
		{"cancel-after-prefix", 200, true, true, "cancelled"},
		{"status-only", 200, false, false, "ok"},
		{"429", 429, true, false, "response_error"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var handled atomic.Int32
			prefix := make(chan struct{}, 1)
			release := make(chan struct{})
			srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				handled.Add(1)
				_, _ = io.Copy(io.Discard, r.Body)
				w.WriteHeader(tc.status)
				_, _ = io.WriteString(w, "{}")
				w.(http.Flusher).Flush()
				select {
				case prefix <- struct{}{}:
				default:
				}
				select {
				case <-r.Context().Done():
				case <-release:
				case <-time.After(2 * time.Second):
				}
			}))
			defer srv.Close()
			defer close(release)
			s := &semanticGuide{database: srv.URL, client: srv.Client()}
			trace := &guideEvidenceTrace{}
			var decoded any
			var out any
			if tc.needsJSON {
				out = &decoded
			}
			ctx, cancel := context.WithTimeout(context.Background(), 350*time.Millisecond)
			defer cancel()
			if tc.cancel {
				go func() {
					select {
					case <-prefix:
						cancel()
					case <-ctx.Done():
					}
				}()
			}
			start := time.Now()
			status, err := s.callObserved(ctx, http.MethodPost, "/fixture", false, map[string]int{"synthetic": 1}, out, trace, "qdrant_points_query")
			if handled.Load() != 1 || len(trace.Upstream) != 1 || trace.Upstream[0].Outcome != tc.outcome {
				t.Fatalf("wrong outcome or retry: status=%d err=%v calls=%d trace=%+v", status, err, handled.Load(), trace.Upstream)
			}
			// A caller can cancel before net/http has parsed the headers already put
			// on the wire. Other cases must retain their actual response status.
			if (!tc.cancel || status != 0) && (status != tc.status || trace.Upstream[0].FirstByte == nil) {
				t.Fatalf("incorrect response metadata: status=%d trace=%+v", status, trace.Upstream)
			}
			if (err == nil) != (tc.outcome == "ok") {
				t.Fatal("incomplete or unsuccessful response counted as success")
			}
			if elapsed := time.Since(start); elapsed > 1200*time.Millisecond {
				t.Fatalf("body processing exceeded existing context: %v", elapsed)
			}
		})
	}
}
