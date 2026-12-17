package httpapi

import (
	"context"
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
)

type guideInput struct {
	Semantic bool   `json:"semantic"`
	Query    string `json:"query"`
	Category string `json:"category"`
	Budget   string `json:"budget"`
	Cheapest bool   `json:"cheapest"`
}

type guideFilters struct {
	Keyword     string `json:"keyword"`
	ProductType string `json:"product_type,omitempty"`
	Category    string `json:"category"`
	MaxCents    int64  `json:"max_cents"`
	Cheapest    bool   `json:"cheapest"`
}

var budgetToken = regexp.MustCompile(`(?i)(?:预算|不超过|最多|低于)?\s*(-?[0-9]+(?:\.[0-9]+)?)\s*(?:元|块)(?:以内|以下|左右)?`)

// Types in this small catalog vocabulary are hard filters, not model suggestions.
// Detect specific names before substrings (for example, 鼠标垫 before 鼠标).
var guideTypes = regexp.MustCompile(`操作手册|使用手册|用户手册|部署手册|说明书|口袋书|操作指南|使用指南|指南针|手册|教程|指南|鼠标垫|鼠标贴|鼠标脚贴|鼠标|键盘膜|键盘|耳机盒|耳机|扩展坞|数据线|充电器|台灯|风扇|水壶|背包|登机箱|白板|内胆包|收纳盒|中性笔`)
var leadingGuideBudget = regexp.MustCompile(`^([0-9]+(?:\.[0-9]+)?)\s*(.+)$`)

func guideProductType(keyword string) string {
	types := guideTypes.FindAllString(keyword, -1)
	for _, typ := range types {
		if strings.HasSuffix(keyword, typ) {
			return canonicalGuideType(typ)
		}
	}
	if len(types) == 0 {
		return ""
	}
	for _, typ := range types[1:] {
		if typ != types[0] {
			return "" // Ambiguous intent: do not arbitrarily choose one type.
		}
	}
	return canonicalGuideType(types[0])
}

func canonicalGuideType(typ string) string {
	switch typ {
	case "操作手册", "使用手册", "用户手册", "部署手册", "说明书", "口袋书", "操作指南", "使用指南", "手册", "教程", "指南":
		return "手册"
	}
	return typ
}

// Keep a lexical anchor for unrecognized intent. Do not ask the vector index
// to fill a result list from unrelated products when the query has no match.
func guideCandidateFilters(f guideFilters) guideFilters {
	switch f.ProductType {
	case "":
		return f
	case "手册":
		f.Keyword = strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(guideTypes.ReplaceAllStringFunc(f.Keyword, func(term string) string {
			if canonicalGuideType(term) == "手册" {
				return ""
			}
			return term
		})), "的"))
	default:
		f.Keyword = ""
	}
	return f
}

var moneyToken = regexp.MustCompile(`^[0-9]{1,7}(?:\.[0-9]{1,2})?$`)
var guidePhrases = strings.NewReplacer("帮我找", "", "帮我挑", "", "我想买", "", "我想要", "", "推荐", "", "优先便宜", "", "便宜优先", "", "价格从低到高", "", "要有货", "", "有货", "", "，", " ", "。", " ", "、", " ", ",", " ")

func cents(s string) (int64, error) {
	if !moneyToken.MatchString(s) {
		return 0, invalid
	}
	a, b, _ := strings.Cut(s, ".")
	n, _ := strconv.ParseInt(a, 10, 64)
	if len(b) == 1 {
		b += "0"
	}
	c, _ := strconv.ParseInt(b, 10, 64)
	n = n*100 + c
	if n < 1 || n > 100000000 {
		return 0, invalid
	}
	return n, nil
}

func parseGuide(in guideInput) (guideFilters, error) {
	q := strings.TrimSpace(in.Query)
	f := guideFilters{Category: strings.TrimSpace(in.Category), Cheapest: in.Cheapest || strings.Contains(q, "便宜优先") || strings.Contains(q, "优先便宜") || strings.Contains(q, "价格从低到高")}
	if utf8.RuneCountInString(q) > 160 || utf8.RuneCountInString(f.Category) > 40 {
		return f, invalid
	}
	budgets := budgetToken.FindAllStringSubmatch(q, -1)
	if len(budgets) > 1 {
		return f, invalid
	}
	if len(budgets) == 1 {
		cost, e := cents(budgets[0][1])
		if e != nil {
			return f, e
		}
		f.MaxCents = cost
		q = budgetToken.ReplaceAllString(q, " ")
	}
	if explicit := strings.TrimSpace(in.Budget); explicit != "" {
		cost, e := cents(explicit)
		if e != nil {
			return f, e
		}
		if f.MaxCents == 0 || cost < f.MaxCents {
			f.MaxCents = cost
		}
	}
	f.Keyword = strings.TrimSpace(guidePhrases.Replace(q))
	f.Keyword = strings.TrimSpace(strings.TrimPrefix(f.Keyword, "的"))
	f.Keyword = strings.Join(strings.Fields(f.Keyword), " ")
	// Only interpret a bare number as a budget for an exact known noun, e.g. 200鼠标.
	// Never reinterpret sizes or model numbers in general free-text queries.
	if len(budgets) == 0 {
		if parts := leadingGuideBudget.FindStringSubmatch(f.Keyword); len(parts) == 3 && guideProductType(parts[2]) == parts[2] {
			cost, err := cents(parts[1])
			if err != nil {
				return f, err
			}
			if f.MaxCents == 0 || cost < f.MaxCents {
				f.MaxCents = cost
			}
			f.Keyword = parts[2]
		}
	}
	if f.MaxCents > 0 || f.Category != "" || f.Cheapest {
		switch f.Keyword {
		case "商品", "一些商品", "东西", "产品", "所有商品", "全部商品", "有什么商品", "有什么", "都有哪些":
			f.Keyword = ""
		}
	}
	f.ProductType = guideProductType(f.Keyword)
	if utf8.RuneCountInString(f.Keyword) > 100 || (f.Keyword == "" && f.Category == "" && f.MaxCents == 0 && !f.Cheapest) {
		return f, invalid
	}
	return f, nil
}

func guideTypeAccessories(typ string) []string {
	switch typ {
	case "鼠标":
		return []string{"鼠标垫", "鼠标贴", "鼠标脚贴"}
	case "键盘":
		return []string{"键盘膜"}
	case "耳机":
		return []string{"耳机盒"}
	case "手册":
		return []string{"指南针"}
	}
	return nil
}

func guideSQL(f guideFilters) (string, []any) {
	q := "SELECT " + fields + visible + " AND p.stock>0"
	args := []any{}
	if f.ProductType != "" {
		names := []string{f.ProductType}
		if f.ProductType == "手册" {
			names = []string{"手册", "说明书", "口袋书", "指南", "教程"}
		}
		q += " AND (" + strings.TrimSuffix(strings.Repeat("LOCATE(?,p.name)>0 OR ", len(names)), " OR ") + ")"
		for _, name := range names {
			args = append(args, name)
		}
		for _, accessory := range guideTypeAccessories(f.ProductType) {
			q += " AND LOCATE(?,p.name)=0"
			args = append(args, accessory)
		}
	}
	for _, term := range strings.SplitN(f.Keyword, " ", 6) {
		if term != "" {
			q += " AND (LOCATE(?,p.name)>0 OR LOCATE(?,p.description)>0 OR LOCATE(?,p.category)>0)"
			args = append(args, term, term, term)
		}
	}
	if f.Category != "" {
		q += " AND p.category=?"
		args = append(args, f.Category)
	}
	if f.MaxCents > 0 {
		q += " AND p.price_cents<=?"
		args = append(args, f.MaxCents)
	}
	if f.Cheapest {
		q += " ORDER BY p.price_cents ASC,p.id DESC"
	} else {
		q += " ORDER BY p.id DESC"
	}
	return q + " LIMIT 24", args
}

func (m *market) guideProducts(ctx context.Context, f guideFilters) ([]product, error) {
	query, args := guideSQL(f)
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
		var p product
		if e = p.scan(rows); e != nil {
			return nil, e
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

var likelyPrivateGuide = regexp.MustCompile(`@|[0-9]{7,}`)

func (m *market) guide(r request) (any, error) {
	var in guideInput
	if r.read(&in) != nil {
		return nil, invalid
	}
	f, e := parseGuide(in)
	if e != nil {
		return nil, e
	}
	if in.Semantic && f.Keyword != "" && !likelyPrivateGuide.MatchString(in.Query) {
		if out := m.semanticResults(r, f); len(out) > 0 {
			return gin.H{"filters": f, "products": out, "mode": "semantic"}, nil
		}
	}
	rules := f
	if f.ProductType == "手册" {
		rules = guideCandidateFilters(f)
	}
	out, e := m.guideProducts(r.ctx, rules)
	return gin.H{"filters": f, "products": out, "mode": "rules"}, e
}

func (m *market) semanticResults(r request, f guideFilters) []product {
	s := m.guideSemantic
	if s == nil {
		return nil
	}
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
	broad := guideCandidateFilters(f)
	candidates, e := m.guideProducts(ctx, broad)
	if e != nil || len(candidates) == 0 {
		return nil
	}
	ranked, e := s.rank(ctx, f.Keyword, candidates)
	if e != nil || len(ranked) == 0 {
		return nil
	}
	fresh, e := m.guideProducts(r.ctx, broad)
	if e != nil {
		return nil
	}
	current := map[int64]product{}
	for _, p := range fresh {
		current[p.ID] = p
	}
	out := []product{}
	for _, p := range ranked {
		if now, ok := current[p.ID]; ok && s.pointSignature(now) == s.pointSignature(p) {
			out = append(out, now)
		}
	}
	if f.Cheapest {
		sort.SliceStable(out, func(i, j int) bool { return out[i].Price < out[j].Price })
	}
	return out
}
