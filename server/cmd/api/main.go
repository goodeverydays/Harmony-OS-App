package main

import (
	"bytes"
	"context"
	"database/sql"
	"log"
	"net/http"
	"net/url"
	"os"
	"time"

	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/delivery"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/httpapi"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/platform"
	"github.com/redis/go-redis/v9"
)

func main() {
	if len(os.Args) == 2 && os.Args[1] == "guide-index" {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		db := platform.Open("commerce", "commerce", "COMMERCE_PASSWORD")
		defer db.Close()
		n, err := httpapi.RefreshGuideRecall(ctx, db)
		if err != nil {
			log.Fatalf("guide index refresh failed (points already written: %d): %v", n, err)
		}
		log.Printf("guide index refresh complete (new or changed points: %d)", n)
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "guide-config-check" {
		if !httpapi.GuideAIConfigured() {
			os.Exit(1)
		}
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "probe" {
		client := http.Client{Timeout: 2 * time.Second, Transport: &http.Transport{}}
		response, err := client.Get("http://127.0.0.1:8080/readyz")
		if err != nil || response.StatusCode != http.StatusNoContent {
			os.Exit(1)
		}
		response.Body.Close()
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "worker" {
		db := platform.Open("commerce", "commerce", "COMMERCE_PASSWORD")
		broker := url.URL{Scheme: "amqp", Host: platform.Required("RABBIT_ADDR"), User: url.UserPassword("mall", platform.Required("RABBIT_PASSWORD"))}
		go delivery.Run(db, broker.String())
		mux := http.NewServeMux()
		mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
			if !delivery.Ready() {
				w.WriteHeader(503)
				return
			}
			w.WriteHeader(204)
		})
		worker := http.Server{Addr: ":8080", Handler: mux, ReadHeaderTimeout: 3 * time.Second, IdleTimeout: 10 * time.Second}
		log.Fatal(worker.ListenAndServe())
		return
	}
	codeKey := platform.Secret("CODE_KEY")
	jwtKey := platform.Secret("JWT_KEY")
	if bytes.Equal(codeKey, jwtKey) {
		log.Fatal("independent keys required")
	}
	cache := redis.NewClient(&redis.Options{Addr: platform.Required("REDIS_ADDR"), MaxRetries: -1})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if cache.Ping(ctx).Err() != nil {
		log.Fatal("redis unavailable")
	}
	accounts := auth.Service{Redis: cache, CodeKey: codeKey, Send: platform.SendMail, Databases: map[string]*sql.DB{
		"buyer":  platform.Open("buyer", "buyer_auth", "BUYER_PASSWORD"),
		"seller": platform.Open("seller", "seller_auth", "SELLER_PASSWORD"),
		"admin":  platform.Open("admin", "admin_auth", "ADMIN_PASSWORD"),
	}}
	sessions, err := auth.NewSessions(&accounts, jwtKey)
	if err != nil {
		log.Fatal("session initialization failed")
	}
	commerce := platform.Open("commerce", "commerce", "COMMERCE_PASSWORD")
	go httpapi.ExpireOrders(commerce)
	server := http.Server{Addr: ":8080", Handler: httpapi.Router(sessions, commerce), ReadTimeout: 10 * time.Second, WriteTimeout: 20 * time.Second, IdleTimeout: time.Minute}
	log.Fatal(server.ListenAndServe())
}
