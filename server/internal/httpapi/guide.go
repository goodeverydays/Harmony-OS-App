package httpapi

import (
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
)

type guideInput struct {
	Query    string `json:"query"`
	Category string `json:"category"`
	Budget   string `json:"budget"`
	Cheapest bool   `json:"cheapest"`
}

type guideFilters struct {
	Keyword  string `json:"keyword"`
	Category string `json:"category"`
	MaxCents int64  `json:"max_cents"`
	Cheapest bool   `json:"cheapest"`
}

var budgetToken = regexp.MustCompile(`(?i)(?:预算|不超过|最多|低于)?\s*([0-9]{1,7}(?:\.[0-9]{1,2})?)\s*(?:元|块)(?:以内|以下|左右)?`)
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
	if utf8.RuneCountInString(f.Keyword) > 100 || (f.Keyword == "" && f.Category == "" && f.MaxCents == 0 && !f.Cheapest) {
		return f, invalid
	}
	return f, nil
}

func guideSQL(f guideFilters) (string, []any) {
	q := "SELECT " + fields + visible + " AND p.stock>0"
	args := []any{}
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

func (m *market) guide(r request) (any, error) {
	var in guideInput
	if r.read(&in) != nil {
		return nil, invalid
	}
	f, e := parseGuide(in)
	if e != nil {
		return nil, e
	}
	query, args := guideSQL(f)
	select {
	case m.readers <- struct{}{}:
		defer func() { <-m.readers }()
	default:
		return nil, unavailable
	}
	rows, e := m.db.QueryContext(r.ctx, query, args...)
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
	return gin.H{"filters": f, "products": out, "mode": "rules"}, rows.Err()
}
