// Command gateway is the sole published endpoint in the delivery stack.
package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"time"
)

const certFile = "/tls/cert.pem"

func handler(upstream *url.URL, ready func(context.Context) bool) http.Handler {
	proxy := &httputil.ReverseProxy{
		Transport: &http.Transport{ResponseHeaderTimeout: 18 * time.Second, IdleConnTimeout: 45 * time.Second},
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(upstream)
			r.SetXForwarded()
		},
		ErrorLog:     log.New(io.Discard, "", 0),
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) { w.WriteHeader(502) },
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "no-store")
		if r.URL.Path == "/readyz" && r.Method == http.MethodGet {
			if ready(r.Context()) {
				w.WriteHeader(204)
			} else {
				w.WriteHeader(503)
			}
			return
		}
		if !strings.HasPrefix(r.URL.Path, "/api/v1/") {
			http.NotFound(w, r)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 16384)
		proxy.ServeHTTP(w, r)
	})
}

func dependencies(ctx context.Context) bool {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	for _, endpoint := range []string{"http://api:8080/readyz", "http://worker:8080/readyz", "http://mailpit:8025/readyz"} {
		req, _ := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
		res, err := local.Do(req)
		if err != nil {
			return false
		}
		res.Body.Close()
		if res.StatusCode < 200 || res.StatusCode >= 300 {
			return false
		}
	}
	return true
}

var local = &http.Client{Transport: &http.Transport{IdleConnTimeout: time.Minute}}

func probe() bool {
	pem, err := os.ReadFile(certFile)
	pool := x509.NewCertPool()
	if err != nil || !pool.AppendCertsFromPEM(pem) {
		return false
	}
	tr := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}}
	client := &http.Client{Transport: tr, Timeout: 3 * time.Second}
	res, err := client.Get("https://127.0.0.1:8443/readyz")
	if err != nil {
		return false
	}
	res.Body.Close()
	return res.StatusCode == 204
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "probe" {
		if !probe() {
			os.Exit(1)
		}
		return
	}
	target, _ := url.Parse("http://api:8080")
	server := http.Server{Addr: ":8443", Handler: handler(target, dependencies),
		TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12}, ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: 10 * time.Second, WriteTimeout: 25 * time.Second, IdleTimeout: 45 * time.Second,
		MaxHeaderBytes: 16384}
	log.Fatal(server.ListenAndServeTLS(certFile, "/tls/key.pem"))
}
