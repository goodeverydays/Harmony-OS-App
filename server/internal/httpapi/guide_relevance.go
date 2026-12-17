package httpapi

import (
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Chinese compounds tend to put the object last. Probe a short suffix across
// the catalog, then require stronger evidence on each row in Go. Never split
// a model number or an alphabetic identifier into arbitrary suffixes.
func (p guidePlan) probe() string {
	runes := []rune(p.focus)
	if len(runes) >= 4 && unicode.Is(unicode.Han, runes[0]) {
		return string(runes[len(runes)-2:])
	}
	return p.focus
}

func wordEdge(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) }

// A Han suffix can follow a modifier, but a longer compound with more Han
// characters to its right may refer to a different item. Latin terms require
// whole words, not a substring of some other model or brand.
func titleMatch(title, term string) bool {
	if term == "" {
		return false
	}
	first, _ := utf8.DecodeRuneInString(term)
	han := unicode.Is(unicode.Han, first)
	for base := 0; base < len(title); {
		offset := strings.Index(title[base:], term)
		if offset < 0 {
			break
		}
		i := base + offset
		j := i + len(term)
		before, _ := utf8.DecodeLastRuneInString(title[:i])
		after, _ := utf8.DecodeRuneInString(title[j:])
		if han && (j == len(title) || !unicode.Is(unicode.Han, after)) {
			return true
		}
		if !han && (i == 0 || wordEdge(before) || unicode.Is(unicode.Han, before)) && (j == len(title) || wordEdge(after) || unicode.Is(unicode.Han, after)) {
			return true
		}
		base = j
	}
	return false
}

func (p guidePlan) evidence(item product) int {
	title := strings.ToLower(item.Name)
	category := strings.ToLower(item.Category)
	desc := strings.ToLower(item.Description)
	all := title + "\n" + category + "\n" + desc
	for _, term := range p.excluded {
		if strings.Contains(all, term) {
			return 0
		}
	}
	for _, term := range p.required {
		if !strings.Contains(all, term) {
			return 0
		}
	}
	if p.focus == "" {
		// Only explicit hard constraints.
		return 1
	}
	score := 0
	switch {
	case titleMatch(title, p.focus):
		score = 4
	case category == p.focus:
		score = 3
	case titleMatch(desc, p.focus) && !strings.Contains(title, p.focus):
		score = 2
	default:
		// Support a split modifier + object only with lexical evidence.
		// Never admit a bare weak suffix of a long unrelated query.
		r := []rune(p.focus)
		if len(r) < 4 || !unicode.Is(unicode.Han, r[0]) {
			return 0
		}
		for i := 2; i <= len(r)-2; i++ {
			suffix := string(r[i:])
			if !titleMatch(title, suffix) {
				continue
			}
			if strings.Contains(all, string(r[:i])) {
				score = 3
				break
			}
		}
	}
	if score > 0 && p.scene != "" && strings.Contains(all, p.scene) {
		score++
	}
	return score
}

const guideBatch = 24

func (p guidePlan) shortlist(rows []product) []product {
	ranked := make([]product, 0, len(rows))
	scores := make(map[int64]int, len(rows))
	for _, item := range rows {
		score := p.evidence(item)
		if score == 0 {
			continue
		}
		scores[item.ID] = score
		ranked = append(ranked, item)
	}
	sort.SliceStable(ranked, func(i, j int) bool {
		return scores[ranked[i].ID] > scores[ranked[j].ID]
	})
	if len(ranked) > guideBatch {
		ranked = ranked[:guideBatch]
	}
	return ranked
}

// Vector hits can reorder locally grounded candidates but cannot add IDs or
// override hard constraints. A missing or failed rerank is just local ranking.
func guideResult(items, ranked []product, cheapest bool) ([]product, string) {
	mode := "rules"
	if len(ranked) > 0 {
		order := map[int64]int{}
		for _, hit := range ranked {
			order[hit.ID] = len(ranked) - len(order)
		}
		for _, item := range items {
			if order[item.ID] > 0 {
				mode = "semantic"
				break
			}
		}
		sort.SliceStable(items, func(i, j int) bool { return order[items[i].ID] > order[items[j].ID] })
	}
	if cheapest {
		sort.SliceStable(items, func(i, j int) bool { return items[i].Price < items[j].Price })
	}
	if mode == "semantic" && len(items) > 8 {
		items = items[:8]
	}
	return items, mode
}
