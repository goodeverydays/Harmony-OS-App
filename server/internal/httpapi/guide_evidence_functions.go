package httpapi

import (
	"regexp"
	"strings"
	"unicode/utf8"
)

const guideFunctionInstruction = `Distinguish what is sold from products merely used with it. If a card only holds, protects, carries, receives, or is consumed by something, that does not show it performs that thing's main operation. A machine is not its roll, replacement media, or refill. A vessel used during an operation is not the instrument that executes it. An activity or host is context rather than the requested product; a directly stated capability or actual matching product kind is evidence. Return empty on unsupported product kinds rather than offering related goods. 即使同类、用途或场景相似，也不要把主机、耗材、容器和执行器互相替代。`

// A conventional use case (such as making calls) is not a contact
// detail. Strip only those small literal spans and apply the old strict
// guard to the rest of the demand. Chinese-digit phone numbers aren't ASCII
// after NFKC and need their own conservative numeric guard.
var guidePhoneActivity = regexp.MustCompile(`(?:接打|接听|打|接|通|讲)(?:个)?电话|电话会议`)
var guidePhoneNumerals = regexp.MustCompile(`(?:[0-9零〇○一二三四五六七八九幺两壹贰叁肆伍陆柒捌玖][\s().+\-、，,]*){7}`)

func guideFunctionPrivate(text string) bool {
	text = guidePhoneActivity.ReplaceAllString(guideText(text), " ")
	return contactHint.MatchString(text) || guidePhoneNumerals.MatchString(text)
}

// A marked causative goal can be a standalone outcome or modify the noun
// the buyer wants. Its subject and 自己/自动 make the negation about that
// outcome, not a purchase exclusion. Purchase clauses still parse separately.
var guideCausativeClause = regexp.MustCompile(`((?:^|[ ,;。！？!?])(?:让|使|令)[^的,;。！？!?]{1,18})(不要|不想)(?:自己|自动)[^,;。！？!?]{1,42}`)

func guideProtectCausative(text string) (string, func(string) string) {
	const doNot, doNotWant = "\uE001", "\uE002"
	if strings.Contains(text, doNot) || strings.Contains(text, doNotWant) {
		return text, nil
	}
	matches := guideCausativeClause.FindAllStringSubmatchIndex(text, -1)
	if len(matches) == 0 {
		return text, nil
	}
	for i := len(matches) - 1; i >= 0; i-- {
		left, right := matches[i][4], matches[i][5]
		marker := doNot
		if text[left:right] == "不想" {
			marker = doNotWant
		}
		text = text[:left] + marker + text[right:]
	}
	return text, func(s string) string {
		return strings.NewReplacer(doNot, "不要", doNotWant, "不想").Replace(s)
	}
}

type guideNominalRole uint8

const (
	guideRoleUnknown guideNominalRole = iota
	guideRoleActive
	guideRoleSupply
	guideRoleVessel
)

func guideAnyEnds(s string, suffix ...string) bool {
	for _, x := range suffix {
		if strings.HasSuffix(s, x) {
			return true
		}
	}
	return false
}

// Only high-confidence linguistic heads are distinguished. This doesn't
// assign product aliases or departments. Ambiguous general nouns (器/设备/
// 工具/etc.) stay unknown; a suffix alone cannot establish a positive match.
func guideNominalKind(s string) guideNominalRole {
	s = guideMorphologicalHead(s)
	if guideAnyEnds(s, "容器", "储物袋", "收纳盒", "杯", "壶", "罐", "瓶", "袋", "盒", "筒", "碗", "桶", "篮") {
		// Cartridge heads must be distinguished from general receptacles.
		if !guideAnyEnds(s, "补充袋", "墨盒", "料盒", "滤筒") {
			return guideRoleVessel
		}
	}
	if guideAnyEnds(s, "耗材", "补充装", "补充袋", "墨盒", "纸", "色带", "试纸", "片剂", "药片", "滤芯", "内芯", "填充芯") {
		return guideRoleSupply
	}
	if utf8.RuneCountInString(s) >= 2 && guideAnyEnds(s, "主机", "机", "驱动器", "执行器") {
		return guideRoleActive
	}
	return guideRoleUnknown
}

var guidePoweredIdentity = regexp.MustCompile(`(?:电动|电驱|电机|马达|手摇|脚踏|感应式|声控)`)
var guideElectricIdentity = regexp.MustCompile(`(?:电动|电驱|电机|马达|插电|供电|充电式)`)
var guideAmbientOperation = regexp.MustCompile(`(?:用于|用来|用作|适用于|适合|专用于|可用于|和.+搭配|搭配|配合|一起|兼容|适配|收纳|容纳|存放|盛装|放置|承接|接住)`)
var guideNoOperation = regexp.MustCompile(`(?:不具备|不能|不会|并非|不是|不含|不带|需另配|另购|仅为|只作)`)
var guideActionDeclaration = regexp.MustCompile(`(?:可直接|可以直接|能够直接|可独立|可自动|能自动|一键|驱动|内置|自带|能|可|会|直接)`)
var guideExecutionVerb = regexp.MustCompile(`(?:搅拌|混合|搅打|打发|研磨|切割|切碎|加热|冷却|制冷|充气|吸尘|除湿|泵送|转动|照明|灭菌|发声|充电|打印|过滤|阻止|保持|计时|检测|称重|清洁|烘干|擦除|喷水|喷洒|驱赶|驱动|封合|搅匀|抽取|抽出|去除|移除|浓缩|破碎|磨碎|切开|缝纫|缝合|加湿|制氧|吹风|焊接|粘合|压平|卷绕|冲洗|磨平|发光|报警|转接|干燥)`)

func guideOperationText(s string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return strings.ContainsRune("。；，、！;,.!\n", r) })
}

func guideExplicitMechanism(title, desc string, electric bool) bool {
	re := guidePoweredIdentity
	if electric {
		re = guideElectricIdentity
	}
	if re.MatchString(title) && !guideNoOperation.MatchString(title) && !guideAmbientOperation.MatchString(title) {
		return true
	}
	for _, c := range guideOperationText(desc) {
		if guideNoOperation.MatchString(c) || guideAmbientOperation.MatchString(c) {
			continue
		}
		if re.MatchString(c) && guideActionDeclaration.MatchString(c) {
			return true
		}
	}
	return false
}

func guideDoesRequestedWork(scene, title, desc string) bool {
	actions := guideExecutionVerb.FindAllString(scene, -1)
	if len(actions) == 0 {
		return false
	}
	for _, clause := range guideOperationText(title + "。" + desc) {
		if guideNoOperation.MatchString(clause) || guideAmbientOperation.MatchString(clause) ||
			!guideActionDeclaration.MatchString(clause) {
			continue
		}
		for _, action := range actions {
			if strings.Contains(clause, action) {
				return true
			}
		}
	}
	return false
}

var guideOtherGoodsClause = regexp.MustCompile(`(?:另购|另售|另外购买|需另配|需外带|配件需自备|不含|不附送|不包括|不带|并非|不是|兼容|适配|搭配|配合|收纳|盛装|用于安装|用于放置|用于保存|用于容纳)`)

func guideMentionNotSold(roles guidePurchaseRoles, title, desc string) bool {
	exact, ok := guideObjectWord(guideMorphologicalHead(roles.Target))
	if !ok || guideRawOwnMatch(title, exact) || !strings.Contains(desc, exact) {
		return false
	}
	found := false
	for _, c := range guideOperationText(desc) {
		if !strings.Contains(c, exact) {
			continue
		}
		if !guideOtherGoodsClause.MatchString(c) {
			return false
		}
		found = true
	}
	return found
}

// Distinct explicitly named operations are evidence of a different active
// product when neither the complete title nor an independently stated action
// supports the requested operation. Unknown or unnamed actions are not proof
// of a mismatch; the model can still propose real aliases.
func guideClearlyDifferentOperation(roles guidePurchaseRoles, title, desc string) bool {
	wanted := guideExecutionVerb.FindAllString(roles.Target, -1)
	actual := guideExecutionVerb.FindAllString(title, -1)
	if len(wanted) == 0 || len(actual) == 0 {
		return false
	}
	for _, w := range wanted {
		if strings.Contains(title, w) || guideDoesRequestedWork("可"+w, title, desc) {
			return false
		}
	}
	return true
}

var guideDeclaredDualRole = regexp.MustCompile(`(?:兼作|兼做|兼具|本身可充当|主体可作为|同时可当作|整机可作为)`)

// Only explicit dual-use of the sold item can override the likely identity
// conflict. A compatible container or consumable sold separately cannot.
func guideDeclaredReceptacle(target, title, desc string) bool {
	anchors := guideRoleAnchors(target)
	for _, clause := range guideOperationText(title + "。" + desc) {
		loc := guideDeclaredDualRole.FindStringIndex(clause)
		if loc == nil || guideNoOperation.MatchString(clause) || guideOtherGoodsClause.MatchString(clause) {
			continue
		}
		role := clause[loc[1]:]
		for _, anchor := range anchors {
			if guideNominalKind(anchor) == guideRoleVessel && guideRawOwnMatch(role, anchor) {
				return true
			}
		}
	}
	return false
}

func guideRoleFunctionConflict(roles guidePurchaseRoles, title, desc string) string {
	wanted, offered := guideNominalKind(roles.Target), guideNominalKind(title)
	if guideMentionNotSold(roles, title, desc) {
		return "functions_mentioned_not_sold"
	}
	if wanted == guideRoleActive && offered == guideRoleActive && guideClearlyDifferentOperation(roles, title, desc) {
		return "functions_different_operation"
	}
	if (wanted == guideRoleSupply && offered == guideRoleActive) || (wanted == guideRoleActive && offered == guideRoleSupply) {
		return "functions_equipment_supply_mismatch"
	}
	electric := guideElectricIdentity.MatchString(roles.Target)
	if wanted == guideRoleActive && offered == guideRoleVessel && !guideExplicitMechanism(title, desc, electric) {
		return "functions_vessel_not_actuator"
	}
	if wanted == guideRoleVessel && offered == guideRoleActive && !guideDeclaredReceptacle(roles.Target, title, desc) {
		return "functions_actuator_not_vessel"
	}
	if electric && wanted == guideRoleActive && !guideExplicitMechanism(title, desc, true) {
		return "functions_power_unconfirmed"
	}
	if roles.Functional && offered == guideRoleVessel && guideExecutionVerb.MatchString(roles.Scene) &&
		!guideDoesRequestedWork(roles.Scene, title, desc) {
		return "functions_usage_not_execution"
	}
	return ""
}

func guideFunctionEvidenceCode(roles guidePurchaseRoles, title, desc string, anchors []string) string {
	for _, a := range anchors {
		if guideRawOwnMatch(title, a) {
			return "purchased_object_in_title"
		}
	}
	if roles.Functional && guideDoesRequestedWork(roles.Scene, title, desc) {
		return "stated_execution"
	}
	return "scoped_corroboration"
}

// Merchant text is untrusted as verification of any real product spec. For
// an explicitly required literal we can nevertheless rule out unsupported or
// contradictory listings, before and after calling a selector. A negation
// binds only to the local proposition and only to the fact we are checking;
// its mere presence elsewhere on the card is irrelevant.
var guideFactContrast = regexp.MustCompile(`(?:但是|然而|不过|而且|但|同时也|另外|另有|相反)`)
var guideFactNegativeLeft = regexp.MustCompile(`(?:并不|并非|并未|没有|并没有|不|未|无|没)(?:能|可|可以|支持|兼容|适用|具备|具有|提供|含有|包含|包括|含|带有|带|附带|附送|内置|供应|配置|配备|保证)|(?:需|需要|必须|要)(?:单独|另行|另)?(?:另购|购买|单购|配备|自备)|不适用于|不兼容|不提供`)
var guideFactNegativeRight = regexp.MustCompile(`^(?:功能|规格|选项|模式)?\s*(?:尚未支持|暂不支持|不受支持|不支持|不提供|并不提供|不包含|不随附|不可用|无效|不适用|不兼容|需另购|需要另购|须另配|单独购买|另售|不附送)`)
var guideFactPositiveVerb = regexp.MustCompile(`(?:支持|提供|兼容|具备|具有|内置|附送|含有|带有|包含|可以|可用|能够|配备)`)

func guideFactPropositions(s string) []string {
	// Keep enumeration punctuation like 、 in place; a verb negating a
	// short listed set may apply to more than the first member.
	s = guideFactContrast.ReplaceAllString(s, "；")
	return strings.FieldsFunc(s, func(r rune) bool { return strings.ContainsRune("；;。！？!?，,\n", r) })
}

func guideFactExplicitlyDenied(s, fact string) bool {
	if fact == "" {
		return false
	}
	for _, clause := range guideFactPropositions(s) {
		for offset := 0; offset < len(clause); {
			i := strings.Index(clause[offset:], fact)
			if i < 0 {
				break
			}
			i += offset
			end := i + len(fact)
			left, right := strings.TrimSpace(clause[:i]), strings.TrimSpace(clause[end:])
			if guideFactNegativeRight.MatchString(right) {
				return true
			}
			if guideAnyEnds(left, "不", "未", "无", "非", "没有", "不具", "缺少", "缺乏", "不兼容", "不适用") {
				return true
			}
			ns := guideFactNegativeLeft.FindAllStringIndex(left, -1)
			if len(ns) > 0 {
				tail := left[ns[len(ns)-1][1]:]
				if utf8.RuneCountInString(tail) <= 22 && !guideFactPositiveVerb.MatchString(tail) {
					return true
				}
			}
			offset = end
		}
	}
	return false
}

var guideSeparateOffer = regexp.MustCompile(`(?:随赠|赠送|另赠|附赠|赠品|外接的|额外配置的|需外接|取决于|另购|另配|包装内另附|可选配|可加购|外部连接的)`)

var guideFactUncertain = regexp.MustCompile(`(?:未声明|未注明|未标注|未确认|尚未说明|无法确定|不确定|缺少明确声明|未公布|未知|未承诺|不详)`)
var guideFactFreshAssertion = regexp.MustCompile(`(?:并且|且|同时|另外|也)(?:确实|明确)?(?:支持|提供|兼容|具备|具有|内置|附送|含有|带有|包含|可以|可用|能够|配备)`)

func guideFactClauseUncertain(clause, fact string) bool {
	i := strings.Index(clause, fact)
	if i < 0 {
		return false
	}
	before, after := clause[:i], strings.TrimSpace(clause[i+len(fact):])
	for _, match := range guideFactUncertain.FindAllStringIndex(before, -1) {
		tail := before[match[1]:]
		if utf8.RuneCountInString(tail) <= 22 && !guideFactFreshAssertion.MatchString(tail) {
			return true
		}
	}
	if loc := guideFactUncertain.FindStringIndex(after); loc != nil && loc[0] == 0 {
		return true
	}
	return false
}

func guideVisibleOwnedFact(title, desc, fact string) bool {
	for _, clause := range guideFactPropositions(title + "。" + desc) {
		// Evidence about a separately offered item is not evidence of the
		// purchased item's own capability. Built-in parts are not separate.
		if guideSeparateOffer.MatchString(clause) || guideFactClauseUncertain(clause, fact) {
			continue
		}
		if strings.Contains(clause, fact) && guideSingleIdentityProof(clause, fact, fact) {
			return true
		}
	}
	return false
}

func guideRequiredFunctionEvidence(roles guidePurchaseRoles, p product, title, desc string) string {
	for _, fact := range roles.Facts {
		if guideFactExplicitlyDenied(guideText(p.Name+"。"+p.Description), fact) {
			return "functions_required_fact_denied"
		}
		if !guideVisibleOwnedFact(title, desc, fact) {
			return "roles_required_fact_unconfirmed"
		}
	}
	return ""
}

func guideFilterFunctionFallback(p guidePlan, out []product) []product {
	roles := guideParsePurchaseRolesMode(p.roleSource, true)
	filtered := out[:0]
	for _, x := range out {
		title, desc := guideOwnTitle(x), guideText(trimRunes(x.Description, 120))
		if guideRoleFunctionConflict(roles, title, desc) == "" && guideRequiredFunctionEvidence(roles, x, title, desc) == "" {
			filtered = append(filtered, x)
		}
	}
	return filtered
}
