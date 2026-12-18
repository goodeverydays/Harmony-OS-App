package httpapi

import (
	"regexp"
	"strings"
)

const (
	guideCurrencyMark   = `(?:人民币|¥)`
	guideCurrencyUnit   = `(?:元|块钱|块)`
	guideBudgetLabel    = `预算(?:是|为)?`
	guideBudgetSuffix   = `(?:以内|以下|左右)`
	guideUpperStrict    = `(?:低于|不到|少于|小于|不足|<)`
	guideUpperInclusive = `(?:不超过|不高于|不大于|至多|最多|小于等于|低于或等于|少于或等于|<=|≤)`
	guideUpperOperator  = `(?:` + guideUpperInclusive + `|` + guideUpperStrict + `)`
	guidePricePrefix    = `(?:` + guideBudgetLabel + `\s*` + guideUpperOperator + `?|` + guideUpperOperator + `|` + guideCurrencyMark + `)`
	guidePriceNumber    = `-?[0-9]+(?:\.[0-9]+)?`
	guideBadMoneyNumber = `(?:[+]?[0-9]+(?:\.[0-9]+){2,}|[0-9]{1,3}(?:,\s*[0-9]{3})+(?:\.[0-9]+)?|[+][0-9]+(?:\.[0-9]+)?)`
	guideChineseAmount  = `[零〇一二两三四五六七八九十百千万亿壹贰叁肆伍陆柒捌玖拾佰仟点]+`
)

var (
	// Capture the stem, number and suffix as one span so a recognized
	// budget label/operator can never be handed to the product tokenizer.
	budgetToken = regexp.MustCompile(`(?:` +
		guidePricePrefix + `\s*` + guideCurrencyMark + `?\s*` + guidePriceNumber + `\s*` + guideCurrencyUnit + `?\s*` + guideBudgetSuffix + `?|` +
		guidePriceNumber + `\s*(?:` + guideCurrencyUnit + `\s*` + guideBudgetSuffix + `?|以内|以下))`)
	budgetNumber                = regexp.MustCompile(guidePriceNumber)
	guideStrictPrice            = regexp.MustCompile(`^(?:` + guideBudgetLabel + `\s*)?` + guideUpperStrict + `\s*` + guideCurrencyMark + `?\s*-?[0-9]`)
	guideTrailingBudgetModifier = regexp.MustCompile(guideBudgetSuffix + `$`)

	// A minimum or range is not representable by an upper-only SQL plan.
	// Choose every lower stem first so we can reject it rather than accept
	// the trailing suffix as a maximum. Do not misread 不高于/不大于.
	guideLowerMoney   = regexp.MustCompile(`(至少|不低于|不小于|不少于|大于等于|大于|高于|超过预算|超过|>=|≥|>)\s*` + guideCurrencyMark + `?\s*-?[0-9]`)
	guideRangeMoney   = regexp.MustCompile(`[0-9]\s*` + guideCurrencyUnit + `?\s*(?:以上|起步|起售|到\s*(?:人民币|¥)?\s*[0-9]|[-~～至]\s*(?:人民币|¥)?\s*[0-9])`)
	guideBadMoney     = regexp.MustCompile(`(?:` + guidePricePrefix + `\s*` + guideCurrencyMark + `?\s*` + guideBadMoneyNumber + `|` + guideBadMoneyNumber + `\s*` + guideCurrencyUnit + `)`)
	guideForeignMoney = regexp.MustCompile(`(?i)(?:[$€£]|USD|EUR|GBP|HKD)\s*-?[0-9]|[0-9]\s*(?:美元|欧元|英镑|港币|港元)`)
	// Arabic amounts after NFKC are the supported form. A written Chinese
	// amount with an explicit monetary scope must not become a keyword.
	guideWrittenMoney = regexp.MustCompile(`(?:` + guidePricePrefix + `\s*` + guideChineseAmount + `|` + guideChineseAmount + `元\s*(?:以内|以下|以上|左右))`)
)

func unsupportedGuideBudget(text string) bool {
	if guideRangeMoney.MatchString(text) || guideBadMoney.MatchString(text) ||
		guideForeignMoney.MatchString(text) || guideWrittenMoney.MatchString(text) {
		return true
	}
	for _, span := range guideLowerMoney.FindAllStringSubmatchIndex(text, -1) {
		op := text[span[2]:span[3]]
		if (op == "高于" || op == "大于" || op == "超过") && strings.HasSuffix(text[:span[0]], "不") {
			continue
		}
		return true
	}
	return false
}

func (p *guidePlan) applyGuideBudget(text, explicit string) (string, error) {
	if unsupportedGuideBudget(text) {
		return "", invalid
	}
	if explicit != "" {
		if err := p.narrowBudget(explicit); err != nil {
			return "", err
		}
	}
	if bounds := budgetToken.FindAllStringIndex(text, 2); len(bounds) > 1 {
		return "", invalid
	} else if len(bounds) == 1 {
		span := bounds[0]
		price := strings.TrimSpace(text[span[0]:span[1]])
		n, err := cents(budgetNumber.FindString(price))
		if err != nil {
			return "", err
		}
		if guideStrictPrice.MatchString(price) {
			if guideTrailingBudgetModifier.MatchString(price) || n <= 1 {
				return "", invalid
			}
			n--
		}
		if p.MaxCents == 0 || n < p.MaxCents {
			p.MaxCents = n
		}
		return text[:span[0]] + " " + text[span[1]:], nil
	}
	if bound := compactBudget.FindStringSubmatch(text); bound != nil && !measurement.MatchString(bound[2]) {
		if err := p.narrowBudget(bound[1]); err != nil {
			return "", err
		}
		return bound[2], nil
	}
	return text, nil
}
