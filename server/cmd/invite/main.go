package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"flag"
	"log"
	"time"

	"github.com/goodeverydays/Harmony-OS-App/server/internal/auth"
	"github.com/goodeverydays/Harmony-OS-App/server/internal/platform"
)

func main() {
	recipient := flag.String("email", "", "synthetic recipient")
	unbound := flag.Bool("unbound", false, "permit use by a different recipient")
	flag.Parse()
	email, err := auth.Email(*recipient)
	if err != nil {
		log.Fatal("invalid recipient")
	}
	db := platform.Open("issuer", "admin_auth", "ISSUER_PASSWORD")
	defer db.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	token := make([]byte, 32)
	rand.Read(token)
	invitation := hex.EncodeToString(token)
	digest := sha256.Sum256([]byte(invitation))
	var binding any = email
	if *unbound {
		binding = nil
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		log.Fatal("issuer unavailable")
	}
	defer tx.Rollback()
	_, err = tx.ExecContext(ctx, `INSERT INTO invites(digest,bound_email,expires_at)
 VALUES(?,?,UTC_TIMESTAMP()+INTERVAL 1 HOUR)`, digest[:], binding)
	if err != nil || platform.TestMail(email, "Mall admin invitation", invitation) != nil {
		tx.Rollback()
		log.Fatal("could not issue invitation")
	}
	if tx.Commit() != nil {
		log.Fatal("invite commit failed")
	}
}
