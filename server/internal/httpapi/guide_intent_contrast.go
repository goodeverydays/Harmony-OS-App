package httpapi

import (
	"regexp"
	"strings"
)

// A contrast is resolved before purchase exclusions and money are parsed.
// The final check runs after the existing planner has removed controls.
// In particular, an amount, a category or a stock request cannot stand in
// for the affirmative purchase object.
type guideContrastCheck struct {
	active  bool
	kept    string
	dropped string
}

var (
	// These are grammatical operators, not product vocabulary.
	guideContrastUnsupported = regexp.MustCompile(
		`或|还是|二选一|任选|除了|除外|` +
			`不只是|不止|不仅|不单|不光|并非|` +
			`不是只有|不是只要|也不是|并不是|` +
			`(?i:\bor\b)`,
	)

	guideContrastPurpose = regexp.MustCompile(`用于|用来`)
	guideContrastScene   = regexp.MustCompile(`用于|用来|适合`)

	// A discarded span must not carry another operator, purchase
	// instruction, inventory condition, price or preference.
	guideContrastNested = regexp.MustCompile(
		`是|而|但是|并且|以及|或者|还要|又要|同时|` +
			`用于|用来|用作|适合|用的|为了|` +
			`不要|不想|不买|不购买|不考虑|不需要|` +
			`不含|不带|排除|并非|没有|` +
			`推荐|购买|挑选|只找|只买|只要|只选|` +
			`预算|人民币|有货|库存|价格|便宜|低价|` +
			`以内|以下|以上|至少|至多|最多|低于|` +
			`不到|少于|超过|起步|起售`,
	)

	guideContrastCommand = regexp.MustCompile(
		`^(?:请|麻烦|帮我|给我|我想|想|找|买|要|挑|选|推荐)`,
	)

	guideContrastConnector = regexp.MustCompile(
		`^(?:但|但是|而|并|也|和|与|及|却|是|的|不)$|` +
			`(?:但|但是|而|并|也|和|与|及|却|是|不)$`,
	)

	// An ordinary unquoted negative object must be one lexical span.
	// A bounded model may have several Latin/numeric components, such
	// as "AX 20 Pro". A bare number is never a negative product here.
	guideContrastPlain = regexp.MustCompile(`^[\p{Han}A-Za-z]+$`)
	guideContrastModel = regexp.MustCompile(
		`^(?:\p{Han}+ ?)?(?:型号 ?)?` +
			`[A-Za-z][A-Za-z0-9]*(?:[._+-][A-Za-z0-9]+)*` +
			`(?: [A-Za-z0-9]+(?:[._+-][A-Za-z0-9]+)*)*` +
			`(?: ?\p{Han}+)?$`,
	)
	guideContrastCodeMarker = regexp.MustCompile(`[0-9._+-]`)
	guideContrastLetter     = regexp.MustCompile(`[\p{Han}A-Za-z]`)

	// No monetary-looking fragment may be consumed as a model suffix.
	guideContrastMoney = regexp.MustCompile(
		`[¥$€£<>≤≥=]|` +
			`[0-9]\s*(?:元|块|角|分|人民币|美元|欧元)|` +
			`(?:^|\s)[+-]?[0-9]+\.[0-9]+(?:\s|$)|` +
			`(?i:\b(?:cny|rmb|usd|eur|gbp)\b)`,
	)

	// Negative purpose evidence is discarded, so admit only a narrow
	// textual predicate. No numeric, punctuation or nested goal syntax.
	guideContrastPredicate = regexp.MustCompile(`^[\p{Han}A-Za-z]+$`)

	// The existing causative protector handles 自己/自动. This additional
	// form requires a complete, single attributive causative clause.
	guideContrastCausativeHead = regexp.MustCompile(`^(?:让|使|令)[\p{Han} ]{1,18}不要`)
	guideContrastCausative     = regexp.MustCompile(
		`^(?:让|使|令)([\p{Han}]{1,18})不要` +
			`([\p{Han}]{1,18})的([\p{Han}]{1,24})$`,
	)
)

func guideContrastFold(s string) string {
	return strings.ToLower(strings.Join(strings.Fields(s), ""))
}

func guideContrastWords(s string) string {
	return strings.Join(strings.Fields(s), " ")
}

// Keep the existing causative handling intact. Only recognize the
// additional bare-outcome form when its entire clause is bounded.
func guideBareCausativeModifier(clause string) bool {
	m := guideContrastCausative.FindStringSubmatch(strings.TrimSpace(clause))
	if m == nil {
		return false
	}
	for _, part := range m[1:] {
		if strings.ContainsAny(part, "的不是而或和与及") ||
			guideContrastNested.MatchString(part) ||
			guideContrastCommand.MatchString(part) ||
			excludeToken.MatchString(part) {
			return false
		}
	}
	return true
}

// Recognize a complete sibling control without removing anything from the
// text supplied to the budget, stock and preference parsers.
func guideContrastControl(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return false
	}
	rest := budgetToken.ReplaceAllString(s, " ")
	rest = cheapestToken.ReplaceAllString(rest, " ")
	rest = strings.ReplaceAll(rest, "要有货", " ")
	rest = strings.ReplaceAll(rest, "有货", " ")
	return strings.TrimSpace(rest) == ""
}

// Only an independently marked purchase exclusion may remain as a
// sibling exclusion. Its body is still validated by splitGuideExclusions.
func guideContrastExclusionClause(s string) bool {
	s = strings.TrimSpace(s)
	m := excludeToken.FindStringIndex(s)
	if m == nil || m[0] != 0 {
		return false
	}

	body := strings.TrimSpace(s[m[1]:])
	if body == "" || strings.Contains(strings.TrimSuffix(body, "的"), "的") ||
		guideContrastScene.MatchString(body) ||
		guideContrastUnsupported.MatchString(guideContrastFold(body)) ||
		guideContrastMoney.MatchString(body) ||
		budgetToken.MatchString(body) ||
		unsupportedGuideBudget(body) {
		return false
	}
	return true
}

// A trailing scene is a sibling of the product contrast. It must be
// introduced explicitly and must not contain another purchase instruction.
func guideContrastSceneClause(s string) bool {
	s = strings.TrimSpace(s)
	m := guideContrastScene.FindStringIndex(s)
	if m == nil || m[0] != 0 {
		return false
	}

	body := strings.TrimSpace(s[m[1]:])
	return body != "" &&
		!guideContrastScene.MatchString(body) &&
		!excludeToken.MatchString(body) &&
		!guideContrastCommand.MatchString(body) &&
		!strings.ContainsAny(body, "而是或、/|")
}

// The parser consumes a contiguous pair of clauses, or a single clause
// with an explicit internal contrast. It never searches arbitrarily far
// for a possible repair.
type guideContrastPair struct {
	first    int
	last     int
	yes      string
	no       string
	repaired bool
}

func guideReadContrastPair(
	clauses []string, at int, commanded bool,
) (guideContrastPair, error) {
	var pair guideContrastPair
	pair.first, pair.last = at, at

	left, right, ok := strings.Cut(clauses[at], "不是")
	if !ok {
		return pair, invalid
	}
	left = strings.TrimSpace(left)
	right = strings.TrimSpace(right)
	if right == "" {
		return pair, invalid
	}

	if left == "" {
		// 不是 B 而是 A
		if no, yes, found := strings.Cut(right, "而是"); found {
			pair.no = strings.TrimSpace(no)
			pair.yes = strings.TrimSpace(yes)
			pair.repaired = true
		} else if at+1 < len(clauses) {
			// 不是 B， 而是 A
			// 不是 B， 是 A
			next := strings.TrimSpace(clauses[at+1])
			for _, marker := range []string{"而是", "是"} {
				if strings.HasPrefix(next, marker) {
					pair.no = right
					pair.yes = strings.TrimSpace(
						strings.TrimPrefix(next, marker),
					)
					pair.last = at + 1
					pair.repaired = true
					break
				}
			}
		}
	}

	if !pair.repaired {
		switch left {
		case "", "而", "但", "但是":
			// A，不是 B
			// A，而不是 B
			if at == 0 {
				return pair, invalid
			}
			pair.first = at - 1
			pair.yes = strings.TrimSpace(clauses[at-1])
			pair.no = right

		default:
			// A 而不是 B, or an explicitly commanded 找 A 不是 B.
			if strings.HasSuffix(left, "而") {
				left = strings.TrimSpace(strings.TrimSuffix(left, "而"))
			} else if !(commanded && at == 0) &&
				!requestPrefix.MatchString(left) {
				// Bare X不是Y has no independent boundary.
				return pair, invalid
			}
			pair.yes = left
			pair.no = right
		}
	}

	pair.yes = strings.TrimSpace(
		requestPrefix.ReplaceAllString(pair.yes, ""),
	)
	pair.no = strings.TrimSpace(pair.no)

	if pair.yes == "" || pair.no == "" ||
		strings.Contains(pair.yes, "不是") ||
		strings.Contains(pair.no, "不是") ||
		strings.Contains(pair.yes, "而是") ||
		strings.Contains(pair.no, "而是") {
		return pair, invalid
	}

	return pair, nil
}

// Validate a negative product with the real exclusion validator.
// Its ordinary whitespace behavior is correct for purchase lists, but
// a bounded model number in a two-object contrast is one exclusion.
func (p *guidePlan) addGuideContrastObject(body string) error {
	body = guideContrastWords(body)
	flat := guideContrastFold(body)

	if body == "" ||

		strings.ContainsAny(flat, "的和与及或、/|") ||
		guideContrastNested.MatchString(flat) ||
		guideContrastCommand.MatchString(flat) ||
		guideContrastConnector.MatchString(flat) ||
		guideContrastUnsupported.MatchString(flat) ||
		excludeToken.MatchString(flat) ||
		negatedExclusionObject.MatchString(flat) ||
		filler.MatchString(flat) ||
		budgetToken.MatchString(body) ||
		budgetToken.MatchString(flat) ||
		unsupportedGuideBudget(body) ||
		unsupportedGuideBudget(flat) ||
		guideContrastMoney.MatchString(body) ||
		guideContrastMoney.MatchString(flat) ||
		cheapestToken.MatchString(flat) {
		return invalid
	}

	plain := guideContrastPlain.MatchString(body)
	model := guideContrastModel.MatchString(body) &&
		guideContrastCodeMarker.MatchString(body)

	if !plain && !model {
		return invalid
	}

	// Validate every component through the existing hard-exclusion path.
	// Never let a failed validation partially mutate the real plan.
	var checked guidePlan
	if err := checked.addGuideExclusions(body); err != nil {
		return err
	}
	if len(checked.excluded) == 0 || len(p.excluded) >= 4 {
		return invalid
	}

	if len(checked.excluded) > 1 && !model {
		return invalid
	}

	term := strings.Join(checked.excluded, " ")
	if term != strings.ToLower(body) {
		// In particular, do not silently trim a grammatical suffix.
		return invalid
	}
	p.excluded = append(p.excluded, term)
	return nil
}

func guideContrastSafePredicate(s string) bool {
	s = strings.TrimSpace(s)
	flat := guideContrastFold(s)

	return s != "" &&
		guideContrastPredicate.MatchString(s) &&
		!strings.ContainsAny(flat, "不的和或与及而是") &&
		!guideContrastNested.MatchString(flat) &&
		!guideContrastUnsupported.MatchString(flat) &&
		!guideContrastCommand.MatchString(flat) &&
		!excludeToken.MatchString(flat) &&
		!filler.MatchString(flat)
}

// Return the retained affirmative clause and the optional purpose check.
// Both purpose markers must be explicit. An unmarked negative predicate
// could instead be a negative purchase object, so reject that grammar.
func (p *guidePlan) resolveGuideContrastPair(
	pair guideContrastPair,
) (string, guideContrastCheck, error) {
	check := guideContrastCheck{active: true}

	yes := strings.TrimSpace(pair.yes)
	no := strings.TrimSpace(pair.no)

	ym := guideContrastPurpose.FindStringIndex(yes)
	nm := guideContrastPurpose.FindStringIndex(no)

	if nm != nil {
		if nm[0] != 0 || ym == nil ||
			len(guideContrastScene.FindAllStringIndex(yes, -1)) != 1 ||
			len(guideContrastScene.FindAllStringIndex(no, -1)) != 1 {
			return "", check, invalid
		}

		kept := strings.TrimSpace(yes[ym[1]:])
		dropped := strings.TrimSpace(no[nm[1]:])

		if !guideContrastSafePredicate(kept) ||
			!guideContrastSafePredicate(dropped) {
			return "", check, invalid
		}

		pos := guideContrastFold(kept)
		neg := guideContrastFold(dropped)
		if strings.Contains(pos, neg) || strings.Contains(neg, pos) {
			return "", check, invalid
		}

		head := strings.TrimSpace(yes[:ym[0]])
		if head != "" && (excludeToken.MatchString(head) ||
			guideContrastScene.MatchString(head) ||
			guideContrastConnector.MatchString(head)) {
			return "", check, invalid
		}

		check.kept = kept
		check.dropped = dropped
		return yes, check, nil
	}

	// A negative scene cannot become a product. An affirmative purpose
	// preceding an unmarked negation has uncertain scope.
	if guideContrastScene.MatchString(no) ||
		guideContrastScene.MatchString(yes) && !pair.repaired {
		return "", check, invalid
	}

	positive, _ := guideProtectCausative(yes)
	var validation guidePlan
	if _, err := validation.splitGuideExclusions(positive); err != nil ||
		len(validation.excluded) != 0 ||
		guideContrastConnector.MatchString(guideContrastFold(yes)) {
		return "", check, invalid
	}

	if err := p.addGuideContrastObject(no); err != nil {
		return "", check, err
	}
	return yes, check, nil
}

// Input is NFKC-normalized, with the original leading command recorded
// separately. Privacy must already have been decided on the original input.
func (p *guidePlan) splitGuideContrast(
	text string, commanded bool,
) (string, guideContrastCheck, error) {
	var check guideContrastCheck
	flat := guideContrastFold(text)

	if !strings.Contains(flat, "不是") {
		// With no product contrast retain legacy grammar, except complete
		// unhandled contrast operators. Do not globally blacklist characters
		// in unrelated catalogue titles or natural-language preferences.
		if strings.Contains(flat, "而是") {
			return "", check, invalid
		}
		for _, clause := range guideClauseBreak.Split(text, -1) {
			scope := guideContrastFold(clause)
			for _, marker := range []string{"或", "还是", "除了", "不只是", "不仅是", "不光是", "不单是"} {
				if strings.HasPrefix(scope, marker) {
					return "", check, invalid
				}
			}
		}
		return text, check, nil
	}
	if guideContrastUnsupported.MatchString(text) ||
		guideContrastUnsupported.MatchString(flat) {
		return "", check, invalid
	}

	// Do not manufacture operators by deleting whitespace.
	if strings.Count(text, "不是") != 1 ||
		strings.Count(flat, "不是") != 1 ||
		strings.Count(text, "而是") != strings.Count(flat, "而是") ||
		strings.ContainsAny(text, "、/|") {
		return "", check, invalid
	}

	clauses := guideClauseBreak.Split(text, -1)
	at := -1
	for i := range clauses {
		clauses[i] = strings.TrimSpace(clauses[i])
		if strings.Contains(clauses[i], "不是") {
			at = i
		}
	}
	if at < 0 {
		return "", check, invalid
	}

	pair, err := guideReadContrastPair(clauses, at, commanded)
	if err != nil {
		return "", check, err
	}

	yes, check, err := p.resolveGuideContrastPair(pair)
	if err != nil {
		return "", check, err
	}

	// A standalone affirmative purpose requires its immediately preceding
	// purchase object. Never promote a purpose to the purchase subject.
	if check.dropped != "" {
		m := guideContrastPurpose.FindStringIndex(yes)
		if m == nil {
			return "", check, invalid
		}
		if m[0] == 0 {
			if pair.first == 0 {
				return "", check, invalid
			}
			head := strings.TrimSpace(clauses[pair.first-1])
			head = strings.TrimSpace(
				requestPrefix.ReplaceAllString(head, ""),
			)

			if head == "" || guideContrastControl(head) ||
				guideContrastScene.MatchString(head) ||
				excludeToken.MatchString(head) ||
				guideContrastConnector.MatchString(head) ||
				negatedExclusionObject.MatchString(guideContrastFold(head)) {
				return "", check, invalid
			}

			yes = head + "," + yes
			pair.first--
		}
	}

	// Retain complete sibling controls and hard exclusions verbatim.
	// Unknown siblings could introduce another subject, repair, purpose
	// or alternative. Decline them instead of silently dropping them.
	var retained []string
	scenes := len(guideContrastScene.FindAllStringIndex(yes, -1))
	if scenes > 1 {
		return "", check, invalid
	}

	for i, clause := range clauses {
		if i == pair.first {
			retained = append(retained, yes)
		}
		if i >= pair.first && i <= pair.last {
			continue
		}

		if clause == "" {
			if i != 0 && i != len(clauses)-1 {
				return "", check, invalid
			}
			continue
		}

		switch {
		case guideContrastControl(clause):
			// The existing planner owns all price interpretation.
		case guideContrastExclusionClause(clause):
			// The existing exclusion parser owns these clauses.
		case i > pair.last && guideContrastSceneClause(clause):
			scenes++
			if scenes > 1 {
				return "", check, invalid
			}
		default:
			return "", check, invalid
		}

		retained = append(retained, clause)
	}

	result := strings.Join(retained, ",")
	if strings.Contains(result, "不是") ||
		strings.Contains(result, "而是") {
		return "", check, invalid
	}
	return result, check, nil
}

// Verify the actual, finalized search text. The existing planner may have
// removed amounts, stock markers and other controls since the contrast
// was resolved.
func (c guideContrastCheck) valid(p *guidePlan) bool {
	if !c.active {
		return true
	}

	keyword := strings.TrimSpace(strings.ToLower(p.Keyword))
	if keyword == "" {
		return false
	}

	head := keyword
	marks := guideContrastScene.FindAllStringIndex(keyword, -1)
	if len(marks) > 1 {
		return false
	}
	if len(marks) == 1 {
		m := marks[0]
		head = strings.TrimSpace(keyword[:m[0]])
		if head == "" || strings.TrimSpace(keyword[m[1]:]) == "" {
			return false
		}
	}

	flat := guideContrastFold(head)
	if flat == "" ||
		!guideContrastLetter.MatchString(head) ||
		filler.MatchString(flat) ||
		guideContrastControl(head) ||
		guideContrastConnector.MatchString(flat) ||
		guideContrastUnsupported.MatchString(flat) ||
		guideContrastCommand.MatchString(flat) ||

		strings.ContainsAny(flat, "是而或、/|") ||
		strings.Contains(flat, "预算") ||
		strings.Contains(flat, "用的") ||
		strings.Contains(flat, "为了") ||
		strings.Contains(flat, "有货") ||
		strings.Contains(flat, "库存") {
		return false
	}

	subject, scene := guideSubject(keyword)
	if strings.TrimSpace(subject) == "" {
		return false
	}

	// Account for normalized whitespace and multiword models, as well as
	// the original planner's individual required-term conflict checks.
	for _, term := range p.excluded {
		negative := guideContrastFold(term)
		if negative == "" || flat == negative ||
			guideContrastFold(subject) == negative {
			return false
		}
	}

	if c.dropped != "" {
		if guideContrastFold(scene) != guideContrastFold(c.kept) {
			return false
		}

		dropped := guideContrastFold(c.dropped)
		for _, value := range []string{
			p.Keyword, p.roleSource, p.Category, subject, scene,
		} {
			if strings.Contains(guideContrastFold(value), dropped) {
				return false
			}
		}
		for _, term := range p.excluded {
			if strings.Contains(guideContrastFold(term), dropped) {
				return false
			}
		}
	}

	return true
}
