package httpapi

import (
	"strings"
	"testing"
)

func TestGuideRules(t *testing.T) {
	f, e := parseGuide(guideInput{Query: "帮我找 200元以内的无线鼠标，要有货，优先便宜", Budget: "190.25"})
	if e != nil || f.Keyword != "无线鼠标" || f.MaxCents != 19025 || !f.Cheapest {
		t.Fatalf("%+v %v", f, e)
	}
	for _, in := range []guideInput{{}, {Budget: "3.141"}, {Budget: "0"}, {Query: "50元到100元"}, {Query: strings.Repeat("a", 161)}} {
		if _, e := parseGuide(in); e == nil {
			t.Fatalf("accepted %+v", in)
		}
	}
	q, args := guideSQL(guideFilters{Keyword: "a' b", Category: "数码", MaxCents: 30000, Cheapest: true})
	for _, s := range []string{"s.status='active'", "p.status='listed'", "p.stock>0", "p.price_cents<=?", "p.price_cents ASC,p.id DESC", "LIMIT 24"} {
		if !strings.Contains(q, s) {
			t.Fatal(q)
		}
	}
	if len(args) != 8 || strings.Contains(q, "a'") {
		t.Fatalf("%q %+v", q, args)
	}
}
