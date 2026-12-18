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
// IDs or presumed synonyms are encoded here. Model suggestions are not a
// trusted interpreter of negative, price or inventory constraints.
type guidePlan struct {
	guideFilters
	focus          string
	required       []string
	excluded       []string
	scene          string
	semantic       bool
	semanticReason string
	identifyWhole  bool
	roleSource     string
	roleSingle     bool
}

var (
	moneyToken = regexp.MustCompile(`^[0-9]{1,7}(?:\.[0-9]{1,2})?$`)

	compactBudget          = regexp.MustCompile(`^([0-9]{2,6})\s*(\p{Han}{2,})$`)
	measurement            = regexp.MustCompile(`^(?:寸|英寸|厘米|毫米|米|升|毫升|斤|公斤|千克|克|瓦|页|件|个|只|人|张|本|包|支|箱|年|天|号)`)
	cheapestToken          = regexp.MustCompile(`价格从低到高|低价优先|优先便宜|便宜优先`)
	filler                 = regexp.MustCompile(`^(?:商品|产品|东西|有什么|有哪些|都有哪些|(?:所有|全部|一些|有什么|有哪些|都有哪些)(?:商品|东西|产品))$`)
	requestPrefix          = regexp.MustCompile(`^(?:请|麻烦)?(?:帮我|给我|我想|想)?(?:找一找|找找|找|挑选|挑|推荐|买|要)(?:一下|一款|一个|一件|一套|一本)?\s*`)
	wrappers               = strings.NewReplacer("要有货", "", "有货", "", ",", " ", "。", " ", "、", " ", ";", " ")
	excludeToken           = regexp.MustCompile(`(?:不要|别|不想|不)(?:购买|买|考虑)|(?:不要|别)推荐|不要|排除|不含|不带|不需要|不想要`)
	guideClauseBreak       = regexp.MustCompile(`[,;。!?\r\n]+`)
	negatedExclusion       = regexp.MustCompile(`(?:不|不能|不会|不得|不必|不可以|并非|没有|无需)$`)
	negatedExclusionObject = regexp.MustCompile(`^(?:不(?:防|耐|适合|兼容|支持|允许|买|购买|考虑|想|是|含|带|要|选|推荐|得|能|会|用)|不要|别|排除|并非|没有)`)
	unclear                = regexp.MustCompile(`不想|除了|或者|二选一|只能|不是`)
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

func parseGuide(in guideInput) (guidePlan, error) { return parseGuideMode(in, false) }

func parseGuideMode(in guideInput, functions bool) (guidePlan, error) {
	var p guidePlan
	if utf8.RuneCountInString(in.Query) > 160 || utf8.RuneCountInString(in.Category) > 40 || utf8.RuneCountInString(in.Budget) > 24 {
		return p, invalid
	}
	p.Category = strings.TrimSpace(in.Category)

	private := contactHint.MatchString
	if functions {
		private = guideFunctionPrivate
	}

	// Check the original request before removing any evidence.
	contact := private(in.Query)

	text := strings.TrimSpace(norm.NFKC.String(in.Query))
	contact = contact || private(text)

	commanded := requestPrefix.MatchString(text)
	text = requestPrefix.ReplaceAllString(text, "")
	if utf8.RuneCountInString(text) > 160 {
		return p, invalid
	}

	// Preserve the existing check on the command-stripped representation.
	contact = contact || private(text)
	p.semantic = in.Semantic && !contact
	if !in.Semantic {
		p.semanticReason = "semantic_not_requested"
	} else if contact {
		p.semanticReason = "privacy_rule"
	}
	// Isolate a purchase exclusion before interpreting money. A monetary
	// expression inside a negative clause is not the buyer's positive cap.
	if guideBadMoney.MatchString(text) {
		// A grouped amount may otherwise split into separate clauses.
		return p, invalid
	}
	text, contrast, err := p.splitGuideContrast(text, commanded)
	if err != nil {
		return p, invalid
	}
	text, unprotect := guideProtectCausative(text)
	text, err = p.splitGuideExclusions(text)
	if err != nil || unclear.MatchString(text) {
		return p, invalid
	}
	text, err = p.applyGuideBudget(text, strings.TrimSpace(norm.NFKC.String(in.Budget)))
	if err != nil {
		return p, err
	}
	if unprotect != nil {
		text = unprotect(text)
	}
	for _, only := range []string{"只找一", "只买一", "只要一", "只推荐一", "只选一", "只需要一"} {
		if strings.Contains(text, only) {
			p.roleSingle = true
			break
		}
	}
	p.roleSource = strings.TrimSpace(text)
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
	if !contrast.valid(&p) {
		return p, invalid
	}
	if p.Keyword == "" {
		if p.Category == "" && p.MaxCents == 0 && !p.Cheapest {
			return p, invalid
		}
		p.semantic = false
		if p.semanticReason == "" {
			p.semanticReason = "hard_filters_only"
		}
		return p, nil
	}
	subject, scene := guideSubject(strings.ToLower(p.Keyword))
	p.scene = scene
	parts := guideWords.FindAllString(subject, -1)
	if len(parts) < 1 || len(parts) > 8 {
		return p, invalid
	}
	// A hard exclusion must not also be a required search term.
	for _, term := range p.excluded {
		if subject == term {
			return p, invalid
		}
		for _, part := range parts {
			if part == term {
				return p, invalid
			}
		}
	}
	p.focus = parts[len(parts)-1]
	p.required = parts[:len(parts)-1]
	return p, nil
}

// A comma ends the scope of an exclusion. Spaces and 、 separate entries
// inside it. Keep the remaining clauses for both retrieval and role parsing.
func (p *guidePlan) splitGuideExclusions(text string) (string, error) {
	if !excludeToken.MatchString(text) {
		return text, nil
	}
	var positive []string
	for _, clause := range guideClauseBreak.Split(text, -1) {
		head := strings.TrimSpace(clause)
		marks := excludeToken.FindAllStringIndex(clause, -1)
		excluding := false
		for i, m := range marks {
			end := len(clause)
			more := i+1 < len(marks)
			if more {
				end = marks[i+1][0]
			}
			verb, body := clause[m[0]:m[1]], clause[m[1]:end]
			if !excluding && verb == "不要" &&
				guideContrastCausativeHead.MatchString(strings.TrimSpace(clause)) {
				if len(marks) == 1 && guideBareCausativeModifier(clause) {
					continue
				}
				// An unbounded causative is not a negative purchase object.
				// Keep the legacy marked goal handling above; do not let an
				// unsupported, ambiguous goal silently turn into a hard filter.
				return "", invalid
			}
			// 不含X的Y describes Y. A standalone 不含X still excludes X.
			if !excluding && (verb == "不含" || verb == "不带") {
				attr, noun, ok := strings.Cut(body, "的")
				if ok && strings.TrimSpace(attr) != "" && strings.TrimSpace(noun) != "" {
					continue
				}
			}
			if !excluding {
				head = strings.TrimSpace(clause[:m[0]])
				head = strings.TrimSpace(strings.TrimSuffix(head, "、"))
				if negatedExclusion.MatchString(head) {
					return "", invalid
				}
				switch head {
				case "但", "但是", "也", "并且", "我":
					head = ""
				}
				excluding = true
			}
			// Adjacent verbs can invert the meaning, as in 不要不买X.
			if more {
				trimmed := strings.TrimRight(body, " \t")
				if trimmed == body && !strings.HasSuffix(trimmed, "、") {
					return "", invalid
				}
				body = strings.TrimSuffix(trimmed, "、")
			}
			if err := p.addGuideExclusions(body); err != nil {
				return "", err
			}
		}
		if head != "" {
			positive = append(positive, head)
		}
	}
	return strings.Join(positive, ","), nil
}

func (p *guidePlan) addGuideExclusions(body string) error {
	if budgetToken.MatchString(body) || unsupportedGuideBudget(body) {
		return invalid
	}
	for _, entry := range strings.Split(body, "、") {
		terms := strings.Fields(entry)
		if len(terms) == 0 {
			return invalid
		}
		for _, term := range terms {
			term = strings.TrimSuffix(term, "的")
			// Reject nested negation syntax, not every noun beginning with
			// 不. Similarly a leading letter in a name is not a conjunction
			// binding two separate objects.
			middle := []rune(term)
			conjunction := len(middle) > 2 && strings.ContainsAny(string(middle[1:len(middle)-1]), "和或")
			if !guideWords.MatchString(term) || term == "不" || term == "别" ||
				negatedExclusionObject.MatchString(term) || unclear.MatchString(term) ||
				conjunction || len(p.excluded) >= 4 {
				return invalid
			}
			p.excluded = append(p.excluded, strings.ToLower(term))
		}
	}
	return nil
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
