package httpapi

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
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
	return s.checkRecallCollectionObserved(ctx, create, nil)
}

func (s *semanticGuide) checkRecallCollectionObserved(ctx context.Context, create bool, trace *guideEvidenceTrace) error {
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
	status, e := s.callObserved(ctx, "GET", path, false, nil, &state, trace, "qdrant_collection_check")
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
	return s.recallObserved(ctx, text, nil)
}

func (s *semanticGuide) recallObserved(ctx context.Context, text string, trace *guideEvidenceTrace) ([]guidePoint, error) {
	if contactHint.MatchString(norm.NFKC.String(text)) {
		return nil, semanticFailure
	}
	if e := s.checkRecallCollectionObserved(ctx, false, trace); e != nil {
		return nil, guideAIError("recall_collection_unavailable")
	}
	started := time.Now()
	vectors, e := s.embedObserved(ctx, []string{text}, trace)
	if e != nil {
		trace.stage("bge_request", "embedding_unavailable", started)
		return nil, guideAIError("embedding_unavailable")
	}
	trace.stage("bge_request", "ok", started)
	started = time.Now()
	var out struct {
		Result struct{ Points []guidePoint }
		Time   *float64 `json:"time"`
	}
	status, e := s.callObserved(ctx, "POST", s.recallRoute()+"/points/query", false, map[string]any{
		"query": vectors[0], "limit": guideIdentifyLimit, "score_threshold": 0.25,
		"with_payload": true, "with_vector": false,
	}, &out, trace, "qdrant_points_query")
	if e != nil || len(out.Result.Points) > guideIdentifyLimit {
		if status == 404 || status == 400 {
			s.ready.Store(false)
		}
		reason := "recall_transport_or_response"
		if status != 0 && status != 200 {
			reason = fmt.Sprintf("recall_http_%d", status)
		}
		trace.stage("qdrant_points_query", reason, started)
		return nil, guideAIError(reason)
	}
	trace.stage("qdrant_points_query", "ok", started)
	if trace != nil && out.Time != nil && *out.Time >= 0 && *out.Time <= 120 && !math.IsNaN(*out.Time) {
		n := int64(math.Round(*out.Time * 1000))
		trace.QdrantServerMillis = &n
	}
	return out.Result.Points, nil
}

func (s *semanticGuide) validateRecall(hits []guidePoint, current []product) []product {
	items, _ := s.validateRecallHits(hits, current, false)
	return items
}

func (s *semanticGuide) validateRecallHits(hits []guidePoint, current []product, withScores bool) ([]product, map[int64]float64) {
	hardEligible := make(map[int64]product, len(current))
	for _, p := range current {
		hardEligible[p.ID] = p
	}
	out := []product{}
	var scores map[int64]float64
	if withScores {
		scores = make(map[int64]float64, len(hits))
	}
	for _, hit := range hits {
		p, ok := hardEligible[hit.ID]
		if ok && recallEmbeddable(p) && s.pointSignature(p) == hit.Payload["signature"] {
			out = append(out, p)
			if withScores {
				scores[p.ID] = hit.Score
			}
			delete(hardEligible, hit.ID)
		}
	}
	return out, scores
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

// Interleave each stable channel instead of filling all remaining slots with
// lexical matches first. Never spend the vector share on duplicate lexical IDs.
func mixGuideCandidates(lexical, vector []product) []product {
	out := make([]product, 0, guideIdentifyLimit)
	seen, lexicalIDs := map[int64]bool{}, map[int64]bool{}
	for _, p := range lexical {
		if recallEmbeddable(p) {
			lexicalIDs[p.ID] = true
		}
	}
	novel := []product{}
	for _, p := range vector {
		if !lexicalIDs[p.ID] && recallEmbeddable(p) {
			novel = append(novel, p)
		}
	}
	add := func(p product) {
		if len(out) < guideIdentifyLimit && !seen[p.ID] && recallEmbeddable(p) {
			out = append(out, p)
			seen[p.ID] = true
		}
	}
	for i := 0; i < max(len(lexical), len(novel)) && len(out) < guideIdentifyLimit; i++ {
		if i < len(lexical) {
			add(lexical[i])
		}
		if i < len(novel) {
			add(novel[i])
		}
	}
	return out
}

func guideNovelIDs(original []int64, union []product) []int64 {
	have := map[int64]bool{}
	for _, id := range original {
		have[id] = true
	}
	added := []int64{}
	for _, p := range union {
		if !have[p.ID] {
			added = append(added, p.ID)
		}
	}
	return added
}
