// Package delivery bridges committed MySQL intents and RabbitMQ.
// Messages carry identifiers only. State and amounts come from MySQL.
package delivery

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/goodeverydays/Harmony-OS-App/server/internal/httpapi"
)

type job struct {
	Kind string `json:"kind"`
	ID   int64  `json:"source_id"`
}

func (j job) valid() bool {
	return j.ID > 0 && (j.Kind == "checkout" || j.Kind == "buyer" || j.Kind == "seller")
}

// Auth triggers already append to each role's outbox in the ban transaction.
// Copy references repeatedly until a confirmed send sets published_at.
func stage(ctx context.Context, db *sql.DB) error {
	for _, role := range []string{"buyer", "seller"} {
		_, err := db.ExecContext(ctx, `INSERT INTO deliveries(kind,source_id)
 SELECT ?,id FROM `+role+`_auth.outbox WHERE published_at IS NULL AND event_type='account.banned'
 ORDER BY id LIMIT 32 ON DUPLICATE KEY UPDATE source_id=source_id`, role)
		if err != nil {
			return err
		}
	}
	return nil
}

func publishOne(ctx context.Context, db *sql.DB, send func(context.Context, job) error) error {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelReadCommitted})
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var j job
	err = tx.QueryRowContext(ctx, `SELECT kind,source_id FROM deliveries
 WHERE state IN ('waiting','published') AND next_at<=NOW(6)
 ORDER BY next_at,kind,source_id LIMIT 1 FOR UPDATE SKIP LOCKED`).Scan(&j.Kind, &j.ID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if !j.valid() {
		return errors.New("invalid job")
	}
	if err = send(ctx, j); err != nil {
		return err
	}
	// If the process dies after confirmation, the source is still eligible.
	// A missing completion is also recoverable after the visibility timeout.
	if _, err = tx.ExecContext(ctx, `UPDATE deliveries SET state='published',next_at=NOW(6)+INTERVAL 30 SECOND
 WHERE kind=? AND source_id=?`, j.Kind, j.ID); err != nil {
		return err
	}
	if j.Kind != "checkout" {
		if _, err = tx.ExecContext(ctx, "UPDATE "+j.Kind+"_auth.outbox SET published_at=COALESCE(published_at,NOW(6)) WHERE id=?", j.ID); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func handle(ctx context.Context, db *sql.DB, j job) (dead bool, err error) {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelReadCommitted})
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	var state string
	var failures int
	err = tx.QueryRowContext(ctx, "SELECT state,failures FROM deliveries WHERE kind=? AND source_id=? FOR UPDATE", j.Kind, j.ID).Scan(&state, &failures)
	if errors.Is(err, sql.ErrNoRows) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	if state == "dead" {
		return true, nil
	}
	if state != "published" {
		return false, nil
	}
	more, err := httpapi.ApplyDelivery(ctx, tx, j.Kind, j.ID)
	if err != nil {
		// Even if a deadlock has rolled back the entire transaction, only
		// count the failure if the same attempt is still pending.
		tx.Rollback()
		// The operation deadline may itself have fired. Give the failure
		// ledger its own short deadline so a timed-out job also has a limit.
		retryCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		return recordFailure(retryCtx, db, j, failures)
	}
	if more {
		_, err = tx.ExecContext(ctx, "UPDATE deliveries SET state='waiting',next_at=NOW(6) WHERE kind=? AND source_id=?", j.Kind, j.ID)
	} else {
		_, err = tx.ExecContext(ctx, "UPDATE deliveries SET state='done',finished_at=NOW(6) WHERE kind=? AND source_id=?", j.Kind, j.ID)
	}
	if err != nil {
		return false, err
	}
	return false, tx.Commit()
}

func recordFailure(ctx context.Context, db *sql.DB, j job, previous int) (bool, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	dead := previous >= 2
	state := "waiting"
	if dead {
		state = "dead"
	}
	res, err := tx.ExecContext(ctx, `UPDATE deliveries SET state=?,failures=failures+1,next_at=NOW(6)+INTERVAL ? SECOND
 WHERE kind=? AND source_id=? AND state='published' AND failures=?`, state, 1<<previous, j.Kind, j.ID, previous)
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	if err != nil || n == 0 {
		return false, err
	}
	if dead && j.Kind == "checkout" {
		if _, err = tx.ExecContext(ctx, "UPDATE order_requests SET state='review' WHERE id=? AND state='queued'", j.ID); err != nil {
			return false, err
		}
	}
	return dead, tx.Commit()
}
