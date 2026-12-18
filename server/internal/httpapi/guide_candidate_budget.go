package httpapi

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"math"
	"strings"
)

// Fixed sizes are opt-in paired-test controls. Adaptive changes the number of
// already eligible, privacy-screened cards fed to the same selector. Neither
// the Qdrant search size nor the final-model authority or deadline is changed.
type guideCandidateBudget uint8

const (
	guideCandidateUnchanged guideCandidateBudget = 0
	guideCandidateAdaptive  guideCandidateBudget = 49
)

func parseGuideCandidateBudget(s string) guideCandidateBudget {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "8":
		return 8
	case "16":
		return 16
	case "24":
		return 24
	case "48":
		return 48
	case "adaptive":
		return guideCandidateAdaptive
	default:
		return guideCandidateUnchanged
	}
}

type guideBudgetTrace struct {
	Before   int    `json:"before"`
	Offered  int    `json:"offered"`
	Reason   string `json:"reason"`
	Snapshot string `json:"snapshot_sha256"`
}

// Fingerprint only an ordered synthetic fixture snapshot: no account ID,
// demand, card text, credentials, or vector/provider content are recorded.
func guideBudgetSnapshot(cards []guideIdentifyCard, safe map[int64]product) string {
	h := sha256.New()
	var raw [32]byte
	for _, c := range cards {
		p := safe[c.ID]
		binary.LittleEndian.PutUint64(raw[0:8], uint64(c.ID))
		binary.LittleEndian.PutUint64(raw[8:16], uint64(p.Revision))
		binary.LittleEndian.PutUint64(raw[16:24], uint64(p.Price))
		binary.LittleEndian.PutUint64(raw[24:32], uint64(p.Stock))
		_, _ = h.Write(raw[:])
	}
	return hex.EncodeToString(h.Sum(nil))
}

func guideAdaptiveLimit(p guidePlan, cards []guideIdentifyCard, ranked map[int64]float64, lexical []product) (int, string) {
	n := len(cards)
	if n <= 16 {
		return n, "already_small"
	}
	// SQL's bounded complete pool may not be sorted by relevance. Without a
	// validated ranked channel, retain all eligible presented rows to prevent
	// newly hiding older synonyms behind a hard recent/cheap-first prefix.
	top := math.Inf(-1)
	count := 0
	for _, c := range cards {
		if v, ok := ranked[c.ID]; ok && !math.IsNaN(v) && !math.IsInf(v, 0) && v > 0 && v <= 1.001 {
			count++
			top = max(top, v)
		}
	}
	if count < 8 {
		return n, "unranked_or_sparse"
	}
	limit := 16
	reason := "compact_ranked_pool"
	roles := guideParsePurchaseRolesMode(p.roleSource, true)
	if p.Cheapest || guideQuantityWitness(p.Keyword) || roles.Host != "" || len(roles.Facts) > 0 {
		limit, reason = 24, "comparison_or_requirements"
	}
	// Retain the lexical channel and a close cluster around the best score,
	// not a one-size-fits-all score cutoff. Evidence near the boundary can
	// widen the single model call; model abstention never triggers a retry.
	lex := make(map[int64]bool, len(lexical))
	for _, x := range lexical {
		lex[x.ID] = true
	}
	for i, c := range cards {
		v, ok := ranked[c.ID]
		near := ok && !math.IsNaN(v) && v <= 1.001 && v >= top-0.02
		if (lex[c.ID] || near) && i >= limit {
			if i < 24 {
				limit, reason = 24, "coverage_extension"
			} else {
				return n, "uncertain_boundary_full"
			}
		}
	}
	return min(n, limit), reason
}

func applyGuideCandidateBudget(mode guideCandidateBudget, p guidePlan, cards []guideIdentifyCard,
	safe map[int64]product, ranked map[int64]float64, lexical []product, trace *guideEvidenceTrace) ([]guideIdentifyCard, map[int64]product) {
	if mode == guideCandidateUnchanged {
		return cards, safe
	}
	limit, reason := min(len(cards), int(mode)), "fixed_control"
	if mode == guideCandidateAdaptive {
		limit, reason = guideAdaptiveLimit(p, cards, ranked, lexical)
	}
	if trace != nil {
		trace.Budget = &guideBudgetTrace{Before: len(cards), Offered: limit, Reason: reason, Snapshot: guideBudgetSnapshot(cards, safe)}
	}
	if limit == len(cards) {
		return cards, safe
	}
	cards = cards[:limit:limit]
	offered := make(map[int64]product, limit)
	for _, card := range cards {
		offered[card.ID] = safe[card.ID]
	}
	return cards, offered
}
