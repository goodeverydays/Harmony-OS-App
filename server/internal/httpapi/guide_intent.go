package httpapi

import (
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
)

type guideInput struct {
	Semantic bool   `json:"semantic"`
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

// A plan separates hard conditions from preferences. No product names, category
// IDs or presumed synonyms are encoded here. Our model is an embedder, not a
// trusted interpreter of negative, price or inventory constraints.
type guidePlan struct {
	guideFilters
	focus         string
	required      []string
	excluded      []string
	scene         string
	semantic      bool
	identifyWhole bool
}

const amount = `-?[0-9]+(?:\.[0-9]+)?`

var (
	moneyToken = regexp.MustCompile(`^[0-9]{1,7}(?:\.[0-9]{1,2})?$`)
	// Any of a currency unit, a bound or a budget marker is enough.
	budgetToken       = regexp.MustCompile(`(?:(?:预算(?:是|为)?|不超过|至多|最多|低于|¥)\s*¥?\s*` + amount + `\s*(?:元|块钱|块)?(?:以内|以下|左右)?|` + amount + `\s*(?:(?:元|块钱|块)(?:以内|以下|左右)?|以内|以下))`)
	budgetNumber      = regexp.MustCompile(amount)
	unsupportedBudget = regexp.MustCompile(`(?:至少|高于|大于|不低于|超过预算)\s*¥?\s*[0-9]|[0-9]\s*(?:元|块钱|块)?\s*(?:以上|起步|起售|到\s*[0-9]|[-~至]\s*[0-9])`)
	compactBudget     = regexp.MustCompile(`^([0-9]{2,6})\s*(\p{Han}{2,})$`)
	measurement       = regexp.MustCompile(`^(?:寸|英寸|厘米|毫米|米|升|毫升|斤|公斤|千克|克|瓦|页|件|个|只|人|张|本|包|支|箱|年|天|号)`)
	cheapestToken     = regexp.MustCompile(`价格从低到高|低价优先|优先便宜|便宜优先`)
	filler            = regexp.MustCompile(`^(?:商品|产品|东西|有什么|有哪些|都有哪些|(?:所有|全部|一些|有什么|有哪些|都有哪些)(?:商品|东西|产品))$`)
	requestPrefix     = regexp.MustCompile(`^(?:请|麻烦)?(?:帮我|给我|我想|想)?(?:找一找|找找|找|挑选|挑|推荐|买|要)(?:一下|一款|一个|一件|一套|一本)?\s*`)
	wrappers          = strings.NewReplacer("要有货", "", "有货", "", ",", " ", "。", " ", "、", " ", ";", " ")
	excludeToken      = regexp.MustCompile(`(?:不要|排除|别推荐|不含|不带|不需要|不想要|不想买)\s*([^,;。]+)`)
	unclear           = regexp.MustCompile(`不要|排除|别推荐|不含|不带|不需要|不想|除了|或者|二选一|只能|不是|不买`)
	// Numeric, model and Latin tokens must survive planning intact.
	guideWords  = regexp.MustCompile(`\p{Han}+|[a-zA-Z0-9]+(?:[.+_-][a-zA-Z0-9]+)*|[^\p{Han}\s\p{P}\p{S}a-zA-Z0-9]+`)
	contactHint = regexp.MustCompile(`(?i)@|https?://|www\.|电话|手机号码|微信|住址|邮箱|验证码|密码|(?:[0-9][\s().+-]*){7}`)
)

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

func (p *guidePlan) narrowBudget(raw string) error {
	cap, err := cents(raw)
	if err != nil {
		return err
	}
	if p.MaxCents == 0 || cap < p.MaxCents {
		p.MaxCents = cap
	}
	return nil
}

func parseGuide(in guideInput) (guidePlan, error) {
	var p guidePlan
	if utf8.RuneCountInString(in.Query) > 160 || utf8.RuneCountInString(in.Category) > 40 || utf8.RuneCountInString(in.Budget) > 24 {
		return p, invalid
	}
	p.Category = strings.TrimSpace(in.Category)
	text := strings.TrimSpace(norm.NFKC.String(in.Query))
	text = requestPrefix.ReplaceAllString(text, "")
	if unsupportedBudget.MatchString(text) || utf8.RuneCountInString(text) > 160 {
		return p, invalid
	}
	p.semantic = in.Semantic && !contactHint.MatchString(text)
	if explicit := strings.TrimSpace(norm.NFKC.String(in.Budget)); explicit != "" {
		if p.narrowBudget(explicit) != nil {
			return p, invalid
		}
	}
	if bounds := budgetToken.FindAllString(text, 2); len(bounds) > 1 {
		return p, invalid
	} else if len(bounds) == 1 {
		raw := budgetNumber.FindString(bounds[0])
		n, err := cents(raw)
		if err != nil {
			return p, invalid
		}
		if strings.HasPrefix(bounds[0], "低于") {
			n--
			if n < 1 {
				return p, invalid
			}
		}
		if p.MaxCents == 0 || n < p.MaxCents {
			p.MaxCents = n
		}
		text = budgetToken.ReplaceAllString(text, " ")
	} else if x := compactBudget.FindStringSubmatch(text); x != nil && !measurement.MatchString(x[2]) {
		if p.narrowBudget(x[1]) != nil {
			return p, invalid
		}
		text = x[2]
	}
	for _, x := range excludeToken.FindAllStringSubmatch(text, -1) {
		terms := strings.FieldsFunc(x[1], func(r rune) bool { return r == '、' || r == ' ' })
		if len(terms) == 0 {
			return p, invalid
		}
		for _, term := range terms {
			if unclear.MatchString(term) || strings.ContainsAny(term, "和或") {
				return p, invalid
			}
			p.excluded = append(p.excluded, strings.ToLower(term))
		}
	}
	text = excludeToken.ReplaceAllString(text, " ")
	if len(p.excluded) > 4 || unclear.MatchString(text) {
		return p, invalid
	}
	p.Cheapest = in.Cheapest || cheapestToken.MatchString(text)
	text = wrappers.Replace(cheapestToken.ReplaceAllString(text, " "))
	text = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(text), "的"))
	text = requestPrefix.ReplaceAllString(text, "")
	p.Keyword = strings.Join(strings.Fields(text), " ")
	if filler.MatchString(p.Keyword) {
		p.Keyword = ""
	}
	if utf8.RuneCountInString(p.Keyword) > 100 {
		return p, invalid
	}
	if p.Keyword == "" {
		if p.Category == "" && p.MaxCents == 0 && !p.Cheapest {
			return p, invalid
		}
		p.semantic = false
		return p, nil
	}
	subject, scene := guideSubject(strings.ToLower(p.Keyword))
	p.scene = scene
	parts := guideWords.FindAllString(subject, -1)
	if len(parts) < 1 || len(parts) > 8 {
		return p, invalid
	}
	p.focus = parts[len(parts)-1]
	p.required = parts[:len(parts)-1]
	return p, nil
}

// Keep the requested object separate from a usage preference in either order.
// Unmarked space-separated terms are conjunctive, not optional.
func guideSubject(text string) (string, string) {
	for _, marker := range []string{"适合", "用于", "用来"} {
		if before, after, ok := strings.Cut(text, marker); ok {
			if strings.TrimSpace(before) != "" {
				return strings.TrimSpace(before), strings.TrimSpace(after)
			}
			if left, right, ok := strings.Cut(after, "的"); ok && strings.TrimSpace(right) != "" {
				return strings.TrimSpace(right), strings.TrimSuffix(strings.TrimSpace(left), "用")
			}
			return strings.TrimSuffix(strings.TrimSpace(after), "用"), ""
		}
	}
	if left, right, ok := strings.Cut(text, "用的"); ok && strings.TrimSpace(right) != "" {
		return strings.TrimSpace(right), strings.TrimSpace(left)
	}
	return strings.ReplaceAll(text, "的", " "), ""
}
