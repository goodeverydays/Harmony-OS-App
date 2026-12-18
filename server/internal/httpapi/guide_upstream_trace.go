package httpapi

import (
	"context"
	"crypto/tls"
	"errors"
	"net/http/httptrace"
	"sync"
	"time"
)

// Only built for an authenticated, isolated synthetic test trace. Protocol
// callbacks discard addresses, TLS state, transport errors, paths, headers,
// and payloads: the only retained inputs are monotonic durations and flags.
type guideUpstreamTiming struct {
	Phase               string `json:"phase"`
	Outcome             string `json:"outcome"`
	Millis              int64  `json:"ms"`
	Status              int    `json:"http_status,omitempty"`
	Reused              *bool  `json:"reused_connection,omitempty"`
	DNS                 *int64 `json:"dns_ms,omitempty"`
	Connect             *int64 `json:"connect_ms,omitempty"`
	ConnectAttempts     int    `json:"connect_attempts,omitempty"`
	TLS                 *int64 `json:"tls_ms,omitempty"`
	WriteCompleted      *int64 `json:"write_completed_ms,omitempty"`
	FirstByte           *int64 `json:"first_byte_ms,omitempty"`
	FirstByteAfterWrite *int64 `json:"first_byte_after_write_ms,omitempty"`
}

type guideUpstreamClock struct {
	mu                 sync.Mutex
	start              time.Time
	dnsStart, dnsEnd   time.Time
	connStart, connEnd time.Time
	tlsStart, tlsEnd   time.Time
	wrote, firstByte   time.Time
	attempts           int
	reused             *bool
}

func guideElapsed(start, end time.Time) *int64 {
	if start.IsZero() || end.IsZero() || end.Before(start) {
		return nil
	}
	n := end.Sub(start).Milliseconds()
	return &n
}

func guideObserveUpstream(ctx context.Context, t *guideEvidenceTrace, phase string) (context.Context, func(int, error)) {
	if t == nil {
		return ctx, nil
	}
	clock := &guideUpstreamClock{start: time.Now()}
	h := &httptrace.ClientTrace{
		DNSStart: func(httptrace.DNSStartInfo) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if clock.dnsStart.IsZero() {
				clock.dnsStart = time.Now()
			}
		},
		DNSDone: func(httptrace.DNSDoneInfo) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if clock.dnsEnd.IsZero() {
				clock.dnsEnd = time.Now()
			}
		},
		ConnectStart: func(string, string) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			clock.attempts++
			if clock.connStart.IsZero() {
				clock.connStart = time.Now()
			}
		},
		ConnectDone: func(_ string, _ string, err error) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if err == nil && clock.connEnd.IsZero() {
				clock.connEnd = time.Now()
			}
		},
		TLSHandshakeStart: func() {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if clock.tlsStart.IsZero() {
				clock.tlsStart = time.Now()
			}
		},
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if err == nil && clock.tlsEnd.IsZero() {
				clock.tlsEnd = time.Now()
			}
		},
		GotConn: func(ci httptrace.GotConnInfo) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			v := ci.Reused
			clock.reused = &v
		},
		WroteRequest: func(info httptrace.WroteRequestInfo) {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if info.Err == nil {
				clock.wrote = time.Now()
			}
		},
		GotFirstResponseByte: func() {
			clock.mu.Lock()
			defer clock.mu.Unlock()
			if clock.firstByte.IsZero() {
				clock.firstByte = time.Now()
			}
		},
	}
	return httptrace.WithClientTrace(ctx, h), func(status int, err error) {
		now := time.Now()
		clock.mu.Lock()
		m := guideUpstreamTiming{Phase: phase, Outcome: "ok", Millis: now.Sub(clock.start).Milliseconds(), Status: status,
			Reused: clock.reused, DNS: guideElapsed(clock.dnsStart, clock.dnsEnd), Connect: guideElapsed(clock.connStart, clock.connEnd), ConnectAttempts: clock.attempts,
			TLS: guideElapsed(clock.tlsStart, clock.tlsEnd), FirstByte: guideElapsed(clock.start, clock.firstByte), FirstByteAfterWrite: guideElapsed(clock.wrote, clock.firstByte)}
		if phase == "selector_request" && t.selectorMAC != nil {
			// A successful local transport write is not provider delivery.
			m.WriteCompleted = guideElapsed(clock.start, clock.wrote)
		}
		clock.mu.Unlock()
		if err != nil {
			switch {
			case errors.Is(ctx.Err(), context.DeadlineExceeded) || errors.Is(err, context.DeadlineExceeded):
				m.Outcome = "deadline"
			case errors.Is(ctx.Err(), context.Canceled):
				m.Outcome = "cancelled"
			case status > 0:
				m.Outcome = "response_error"
			default:
				m.Outcome = "no_response"
			}
		}
		t.Upstream = append(t.Upstream, m)
	}
}
