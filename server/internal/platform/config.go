package platform

import (
	"context"
	"database/sql"
	"encoding/hex"
	"log"
	"os"
	"time"

	"github.com/go-sql-driver/mysql"
)

func Required(name string) string {
	value := os.Getenv(name)
	if value == "" {
		log.Fatal("missing configuration: ", name)
	}
	return value
}

func Secret(name string) []byte {
	value, err := hex.DecodeString(Required(name))
	if err != nil || len(value) < 32 {
		log.Fatal("invalid secret configuration: ", name)
	}
	return value
}

// Database identifiers and users are supplied by startup code, never by a request.
func Open(user, schema, passwordKey string) *sql.DB {
	config := mysql.NewConfig()
	config.Net = "tcp"
	config.Addr = Required("MYSQL_ADDR")
	config.User = "mall_" + user
	config.Passwd = Required(passwordKey)
	config.DBName = schema
	config.ParseTime = true
	config.Timeout = 3 * time.Second
	config.ReadTimeout = 5 * time.Second
	config.WriteTimeout = 5 * time.Second
	connector, err := mysql.NewConnector(config)
	if err != nil {
		log.Fatal("invalid database configuration")
	}
	db := sql.OpenDB(connector)
	db.SetMaxOpenConns(12)
	db.SetConnMaxLifetime(4 * time.Minute)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if db.PingContext(ctx) != nil {
		log.Fatal("database unavailable: ", schema)
	}
	return db
}
