package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"golang.org/x/text/unicode/norm"
)

// Search the eligible catalog before limiting the local scoring pool. The
// small pilot intentionally pays a bounded number of substring tests per row;
// LOCATE has no wildcard language and user text never enters the SQL source.
func guideSQL(p guidePlan, ids []int64) (string, []any) {
	q := "SELECT " + fields + visible + " AND p.stock>0"
	args := []any{}
	if p.Category != "" {
		q += " AND p.category=?"
		args = append(args, p.Category)
	}
	if p.MaxCents > 0 {
		q += " AND p.price_cents<=?"
		args = append(args, p.MaxCents)
	}
	for _, word := range p.excluded {
		q += " AND LOCATE(?,LOWER(p.name))=0 AND LOCATE(?,LOWER(p.category))=0 AND LOCATE(?,LOWER(p.description))=0"
		args = append(args, word, word, word)
	}
	if len(ids) > 0 {
		q += " AND p.id IN (" + strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",") + ")"
		for _, id := range ids {
			args = append(args, id)
		}
	}
	terms := p.required
	if p.focus != "" {
		terms = append([]string{p.probe()}, terms...)
	}
	for _, term := range terms {
		q += " AND (LOCATE(?,LOWER(p.name))>0 OR LOCATE(?,LOWER(p.description))>0 OR LOCATE(?,LOWER(p.category))>0)"
		args = append(args, term, term, term)
	}
	if p.focus != "" {
		q += " ORDER BY (RIGHT(LOWER(p.name),CHAR_LENGTH(?))=?) DESC, (LOCATE(?,LOWER(p.name))>0) DESC, "
		args = append(args, p.focus, p.focus, p.focus)
	} else {
		q += " ORDER BY "
	}
	if p.Cheapest {
		q += "p.price_cents ASC,"
	}
	q += "p.id DESC"
	if p.identifyWhole {
		if len(ids) == 0 {
			return q + fmt.Sprintf(" LIMIT %d", guideIdentifyLimit+1), args
		}
		return q + fmt.Sprintf(" LIMIT %d", min(len(ids), guideIdentifyLimit)), args
	}
	if p.focus != "" && len(ids) == 0 {
		return q + " LIMIT 96", args
	}
	return q + " LIMIT 24", args
}

func (m *market) guideProducts(ctx context.Context, p guidePlan, ids []int64) ([]product, error) {
	query, args := guideSQL(p, ids)
	select {
	case m.readers <- struct{}{}:
		defer func() { <-m.readers }()
	default:
		return nil, unavailable
	}
	rows, e := m.db.QueryContext(ctx, query, args...)
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	out := []product{}
	for rows.Next() {
		var item product
		if e = item.scan(rows); e != nil {
			return nil, e
		}
		out = append(out, item)
	}
	return out, rows.Err()
}

const (
	guideUnavailable  = "ai_unavailable"
	guideInsufficient = "ai_insufficient_evidence"
)

// Preserve the original input field's decoding and distinguish an explicit
// false from an omitted flag or a server-side semantic short circuit.
type guideSemanticOption struct {
	target any
	rules  bool
}

func (o *guideSemanticOption) UnmarshalJSON(raw []byte) error {
	o.rules = string(raw) == "false"
	return json.Unmarshal(raw, o.target)
}

func (m *market) guide(r request) (any, error) {
	trace := guideTraceFor(r)
	started := time.Now()
	var in guideInput
	body := struct {
		*guideInput
		Semantic guideSemanticOption `json:"semantic"`
	}{&in, guideSemanticOption{target: &in.Semantic}}
	if r.read(&body) != nil {
		return nil, trace.invalid("invalid_body", started)
	}
	functions := m.guideIdentifier != nil && m.guideIdentifier.functionEvidence
	p, e := parseGuideMode(in, functions)
	if e != nil {
		return nil, trace.invalid("invalid_plan", started)
	}
	trace.stage("plan", "ok", started)
	started = time.Now()
	rows, e := m.guideProducts(r.ctx, p, nil)
	if e != nil {
		return nil, e
	}
	items := p.shortlist(rows)
	if functions && !p.semantic {
		items = guideFilterFunctionFallback(p, items)
	}
	trace.stage("local_sql", "ok", started)
	if p.semantic && m.guideIdentifier != nil {
		return m.guideIdentified(r, p, items, trace)
	}
	var ranked []product
	if p.semantic && len(items) > 0 && m.guideSemantic != nil {
		ranked = m.semanticResults(r, p.Keyword, items)
		// Even a timeout or an empty vector response can leave stale prices,
		// stock or seller state. Never fall back to the pre-call snapshot.
		ids := make([]int64, len(items))
		for i, item := range items {
			ids[i] = item.ID
		}
		current, err := m.guideProducts(r.ctx, p, ids)
		if err != nil {
			return nil, err
		}
		items = p.shortlist(current)
		ranked = freshGuideRanks(m.guideSemantic, ranked, items)
	}
	out, mode := guideResult(items, ranked, p.Cheapest)
	reason := p.semanticReason
	if reason == "" {
		switch {
		case m.guideSemantic == nil:
			reason = "selector_not_configured"
		case len(items) == 0:
			reason = "no_local_candidates"
		case mode == "semantic":
			reason = "legacy_vector_ranked"
		default:
			reason = "legacy_rules"
		}
	}
	state := guideUnavailable
	if body.Semantic.rules {
		state = "rules_selected"
	} else if reason == "privacy_rule" || reason == "hard_filters_only" {
		state = guideInsufficient
	}
	response := gin.H{"filters": p.guideFilters, "products": out, "mode": mode, "guide_state": state}
	if trace != nil && reason == "privacy_rule" {
		// Do not disclose even candidate IDs from a privacy-filtered request.
		return trace.response(response, reason, nil), nil
	}
	return trace.response(response, reason, out), nil
}

func freshGuideRanks(s *semanticGuide, ranked, current []product) []product {
	valid := map[int64]string{}
	for _, item := range current {
		valid[item.ID] = s.pointSignature(item)
	}
	out := []product{}
	for _, item := range ranked {
		if valid[item.ID] == s.pointSignature(item) {
			out = append(out, item)
		}
	}
	return out
}

func (m *market) semanticResults(r request, text string, items []product) []product {
	s := m.guideSemantic
	select {
	case s.slots <- struct{}{}:
		defer func() { <-s.slots }()
	default:
		return nil
	}
	ctx, cancel := context.WithTimeout(r.ctx, 3200*time.Millisecond)
	defer cancel()
	allowed, e := m.cache.SetNX(ctx, fmt.Sprintf("mall:guide:semantic:%d", r.actor.ID), 1, 10*time.Second).Result()
	if e != nil || !allowed {
		return nil
	}
	// Public listings can still contain contact details. Keep those rows
	// eligible for local search but never send them to the remote embedder.
	safe := make([]product, 0, len(items))
	for _, item := range items {
		if !contactHint.MatchString(norm.NFKC.String(item.Name + " " + item.Category + " " + item.Description)) {
			safe = append(safe, item)
		}
	}
	ranked, e := s.rank(ctx, text, safe)
	if e != nil {
		return nil
	}
	return ranked
}
