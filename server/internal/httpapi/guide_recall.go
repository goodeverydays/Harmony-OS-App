package httpapi

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"golang.org/x/text/unicode/norm"
)

const (
	guideRecallTimeout = 2300 * time.Millisecond
	guideIndexLimit    = 512
	guideIndexBatch    = 16
)

var (
	errGuideIndexConfig = errors.New("guide recall configuration invalid or disabled")
	errGuideIndexBound  = errors.New("catalog exceeds the guide recall index limit; no vectors written")
)

func guideRecallFromEnv() *semanticGuide {
	if os.Getenv("GUIDE_IDENTIFY_QDRANT_ENABLED") != "true" {
		return nil
	}
	collection := strings.TrimSpace(os.Getenv("GUIDE_IDENTIFY_QDRANT_COLLECTION"))
	legacy := strings.TrimSpace(os.Getenv("GUIDE_QDRANT_COLLECTION"))
	if !collectionPattern.MatchString(collection) || collection == legacy || collection == "mall_products_guide" {
		return nil
	}
	return configuredGuideSemantic(collection)
}

func (s *semanticGuide) recallRoute() string {
	return "/collections/" + s.collection
}

// Do not silently share an index with a different vector size or metric.
func (s *semanticGuide) checkRecallCollection(ctx context.Context, create bool) error {
	if s.ready.Load() && !create {
		return nil
	}
	var state struct {
		Result struct {
			Config struct {
				Params struct {
					Vectors struct {
						Size     int    `json:"size"`
						Distance string `json:"distance"`
					} `json:"vectors"`
				} `json:"params"`
			} `json:"config"`
		} `json:"result"`
	}
	path := s.recallRoute()
	status, e := s.call(ctx, "GET", path, false, nil, &state)
	if status == 404 && create {
		status, e = s.call(ctx, "PUT", path, false, map[string]any{
			"vectors": map[string]any{"size": s.dimensions, "distance": "Cosine"},
		}, nil)
		if e != nil && status != 409 {
			return semanticFailure
		}
		_, e = s.call(ctx, "GET", path, false, nil, &state)
	}
	if e != nil || state.Result.Config.Params.Vectors.Size != s.dimensions ||
		!strings.EqualFold(state.Result.Config.Params.Vectors.Distance, "Cosine") {
		return semanticFailure
	}
	s.ready.Store(true)
	return nil
}

// RefreshGuideRecall runs as a bounded operator command, never a buyer request.
// The read is a current eligible SQL snapshot, not an arbitrary top-N sample.
func RefreshGuideRecall(ctx context.Context, db *sql.DB) (int, error) {
	s := guideRecallFromEnv()
	if s == nil {
		return 0, errGuideIndexConfig
	}
	result, err := db.QueryContext(ctx, "SELECT "+fields+visible+
		fmt.Sprintf(" AND p.stock>0 ORDER BY p.id LIMIT %d", guideIndexLimit+1))
	if err != nil {
		return 0, semanticFailure
	}
	defer result.Close()
	items := []product{}
	for result.Next() {
		var p product
		if p.scan(result) != nil {
			return 0, semanticFailure
		}
		items = append(items, p)
	}
	if result.Err() != nil {
		return 0, semanticFailure
	}
	if len(items) > guideIndexLimit {
		return 0, errGuideIndexBound
	}
	if err := s.checkRecallCollection(ctx, true); err != nil {
		return 0, err
	}
	written := 0
	for start := 0; start < len(items); start += guideIndexBatch {
		n, e := s.refreshRecallBatch(ctx, items[start:min(start+guideIndexBatch, len(items))])
		if e != nil {
			return written, e
		}
		written += n
	}
	return written, nil
}

func recallEmbeddable(p product) bool {
	return p.ID > 0 && !contactHint.MatchString(norm.NFKC.String(p.Name+" "+p.Category+" "+p.Description))
}

func (s *semanticGuide) refreshRecallBatch(ctx context.Context, items []product) (int, error) {
	ids := []int64{}
	for _, p := range items {
		if recallEmbeddable(p) {
			ids = append(ids, p.ID)
		}
	}
	if len(ids) == 0 {
		return 0, nil
	}
	var saved struct{ Result []guidePoint }
	path := s.recallRoute() + "/points"
	if _, e := s.call(ctx, "POST", path, false, map[string]any{"ids": ids, "with_payload": true, "with_vector": false}, &saved); e != nil {
		return 0, e
	}
	versions := make(map[int64]string, len(saved.Result))
	for _, have := range saved.Result {
		versions[have.ID] = have.Payload["signature"]
	}
	input := []string{}
	points := []guidePoint{}
	for _, p := range items {
		if !recallEmbeddable(p) {
			continue
		}
		sig := s.pointSignature(p)
		if versions[p.ID] == sig {
			continue
		}
		points = append(points, guidePoint{ID: p.ID, Payload: map[string]string{"signature": sig}})
		input = append(input, p.Name+" / "+p.Category+" / "+trimRunes(p.Description, 220))
	}
	if len(points) == 0 {
		return 0, nil
	}
	vectors, e := s.embed(ctx, input)
	if e != nil {
		return 0, e
	}
	for i := range points {
		points[i].Vector = vectors[i]
	}
	if _, e := s.call(ctx, "PUT", path+"?wait=true", false, map[string]any{"points": points}, nil); e != nil {
		return 0, e
	}
	return len(points), nil
}

func (s *semanticGuide) recall(ctx context.Context, text string) ([]guidePoint, error) {
	if contactHint.MatchString(norm.NFKC.String(text)) {
		return nil, semanticFailure
	}
	if e := s.checkRecallCollection(ctx, false); e != nil {
		return nil, e
	}
	vectors, e := s.embed(ctx, []string{text})
	if e != nil {
		return nil, e
	}
	var out struct{ Result struct{ Points []guidePoint } }
	status, e := s.call(ctx, "POST", s.recallRoute()+"/points/query", false, map[string]any{
		"query": vectors[0], "limit": guideIdentifyLimit, "score_threshold": 0.25,
		"with_payload": true, "with_vector": false,
	}, &out)
	if e != nil || len(out.Result.Points) > guideIdentifyLimit {
		if status == 404 || status == 400 {
			s.ready.Store(false)
		}
		return nil, semanticFailure
	}
	return out.Result.Points, nil
}

func (s *semanticGuide) validateRecall(hits []guidePoint, current []product) []product {
	hardEligible := make(map[int64]product, len(current))
	for _, p := range current {
		hardEligible[p.ID] = p
	}
	out := []product{}
	for _, hit := range hits {
		p, ok := hardEligible[hit.ID]
		if ok && recallEmbeddable(p) && s.pointSignature(p) == hit.Payload["signature"] {
			out = append(out, p)
			delete(hardEligible, hit.ID)
		}
	}
	return out
}

func mergeGuideRecall(lexical, vector []product) []product {
	out := make([]product, 0, guideIdentifyLimit)
	seen := map[int64]bool{}
	for _, list := range [][]product{lexical, vector} {
		for _, p := range list {
			if len(out) == guideIdentifyLimit {
				return out
			}
			if !seen[p.ID] && recallEmbeddable(p) {
				out = append(out, p)
				seen[p.ID] = true
			}
		}
	}
	return out
}
