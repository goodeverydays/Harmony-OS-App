package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestSemanticRoundTrip(t *testing.T) {
	products := []product{{ID: 1, Revision: 3, Name: "Mouse"}, {ID: 2, Revision: 7, Name: "Quiet keyboard"}}
	saved := []guidePoint{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.Method + " " + r.URL.Path {
		case "GET /collections/test":
			w.WriteHeader(404)
		case "PUT /collections/test":
			w.Write([]byte("{}"))
		case "POST /collections/test/points":
			json.NewEncoder(w).Encode(map[string]any{"result": saved})
		case "POST /v1/embeddings":
			if r.Header.Get("Authorization") != "Bearer fake-test-key" {
				t.Error("missing test bearer")
			}
			var body struct{ Input []string }
			if json.NewDecoder(r.Body).Decode(&body) != nil || len(body.Input) != 3 || body.Input[0] != "quiet equipment" {
				t.Error("bad embedding input")
				w.WriteHeader(400)
				return
			}
			w.Write([]byte(`{"data":[{"index":2,"embedding":[1,0]},{"index":0,"embedding":[1,0]},{"index":1,"embedding":[0,1]}]}`))
		case "PUT /collections/test/points":
			var body struct{ Points []guidePoint }
			if r.URL.Query().Get("wait") != "true" || json.NewDecoder(r.Body).Decode(&body) != nil || len(body.Points) != 2 {
				t.Error("bad upsert")
				w.WriteHeader(400)
				return
			}
			saved = body.Points
			w.Write([]byte("{}"))
		case "POST /collections/test/points/query":
			var q struct{ Filter map[string]any }
			if json.NewDecoder(r.Body).Decode(&q) != nil || q.Filter["must"] == nil {
				t.Error("missing candidate scope")
			}
			outside := guidePoint{ID: 999, Payload: map[string]string{"signature": strings.Repeat("a", 64)}}
			stale := guidePoint{ID: 1, Payload: map[string]string{"signature": "stale"}}
			json.NewEncoder(w).Encode(map[string]any{"result": map[string]any{"points": []guidePoint{outside, stale, saved[1], saved[1]}}})
		default:
			t.Errorf("unexpected %s %s", r.Method, r.URL.Path)
			w.WriteHeader(404)
		}
	}))
	defer srv.Close()
	s := &semanticGuide{provider: srv.URL + "/v1", database: srv.URL, embeddingKey: "fake-test-key", client: srv.Client(), collection: "test", dimensions: 2, model: "mock"}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	ranked, e := s.rank(ctx, "quiet equipment", products)
	if e != nil || len(ranked) != 1 || ranked[0].ID != 2 {
		t.Fatalf("rank result %+v %v", ranked, e)
	}
}
func TestSemanticDisabledAndTLS(t *testing.T) {
	t.Setenv("GUIDE_AI_ENABLED", "false")
	if semanticFromEnv() != nil {
		t.Fatal("external calls enabled unexpectedly")
	}
	for _, u := range []string{"http://api.example", "https://user:secret@api.example", "https://api.example?key=secret"} {
		if guideURL(u, false) {
			t.Fatal("accepted an insecure URL")
		}
	}
}
