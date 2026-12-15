package main

import (
	"bytes"
	"context"
	"database/sql"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/delivery"
	"log"
	"net/http"
	"net/url"
	"os"
	"time"

	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/httpapi"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/platform"
	"github.com/redis/go-redis/v9"
)

func main() {
	if len(os.Args) == 2 && os.Args[1] == "worker" {
		db := platform.Open("commerce", "commerce", "COMMERCE_PASSWORD")
		broker := url.URL{Scheme: "amqp", Host: platform.Required("RABBIT_ADDR"), User: url.UserPassword("mall", platform.Required("RABBIT_PASSWORD"))}
		delivery.Run(db, broker.String())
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
	accounts := auth.Service{Redis: cache, CodeKey: codeKey, Send: platform.TestMail, Databases: map[string]*sql.DB{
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
