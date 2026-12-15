package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

func TestGateway(t *testing.T) {
	calls := 0
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		if r.URL.RequestURI() != "/api/v1/products?q=test" || r.Header.Get("Idempotency-Key") != "key" || r.Header.Get("Authorization") != "Bearer synthetic" {
			t.Error("request not preserved")
		}
		w.WriteHeader(202)
	}))
	defer backend.Close()
	target, _ := url.Parse(backend.URL)
	ok := false
	h := handler(target, func(context.Context) bool { return ok })
	for _, tc := range []struct {
		path   string
		status int
	}{{"/", 404}, {"/readyz", 503}, {"/api/v1/products?q=test", 202}, {"/readyz", 204}} {
		req := httptest.NewRequest("GET", tc.path, nil)
		req.Header.Set("Idempotency-Key", "key")
		req.Header.Set("Authorization", "Bearer synthetic")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != tc.status {
			t.Fatal(tc.path, w.Code)
		}
		if tc.status == 503 {
			ok = true
		}
	}
	if calls != 1 {
		t.Fatal("unexpected upstream request")
	}
}
