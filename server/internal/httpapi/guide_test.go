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

func TestGuideProductIntent(t *testing.T) {
	for _, tc := range []struct {
		input   string
		kind    string
		keyword string
		budget  int64
	}{
		{"100元以内适合图书馆用的鼠标", "鼠标", "适合图书馆用的鼠标", 10000},
		{"100元以下的商品", "", "", 10000},
		{"推荐100元以下所有商品", "", "", 10000},
		{"200鼠标", "鼠标", "鼠标", 20000},
		{"2.4G无线鼠标", "鼠标", "2.4G无线鼠标", 0},
		{"100元以下的鼠标垫", "鼠标垫", "鼠标垫", 10000},
	} {
		f, err := parseGuide(guideInput{Query: tc.input, Semantic: true, Cheapest: true})
		if err != nil || f.ProductType != tc.kind || f.Keyword != tc.keyword || f.MaxCents != tc.budget || !f.Cheapest {
			t.Fatalf("%q: %+v, %v", tc.input, f, err)
		}
	}
	f, err := parseGuide(guideInput{Query: "100元以内适合图书馆用的鼠标", Semantic: true, Cheapest: true})
	if err != nil {
		t.Fatal(err)
	}
	f = guideCandidateFilters(f)
	q, args := guideSQL(f)
	for _, guard := range []string{"s.status='active'", "p.status='listed'", "p.stock>0", "LOCATE(?,p.name)>0", "p.price_cents<=?", "p.price_cents ASC"} {
		if !strings.Contains(q, guard) {
			t.Fatalf("missing %q in %s", guard, q)
		}
	}
	if len(args) != 5 || args[0] != "鼠标" || args[1] != "鼠标垫" || args[2] != "鼠标贴" || args[3] != "鼠标脚贴" || args[4] != int64(10000) ||
		strings.Count(q, "LOCATE(?,p.name)=0") != 3 || strings.Contains(q, "LOCATE(?,p.description)") {
		t.Fatalf("semantic scope lost product type: %s, %v", q, args)
	}
}

func TestGuideManualAndUnknownQueriesDoNotBroaden(t *testing.T) {
	for _, tc := range []struct{ text, typ, anchor string }{
		{"操作手册", "手册", ""},
		{"Linux 操作手册", "手册", "Linux"},
		{"Linux 的 操作手册", "手册", "Linux"},
		{"指南针", "指南针", ""},
		{"水彩颜料", "", "水彩颜料"},
	} {
		f, err := parseGuide(guideInput{Query: tc.text, Semantic: true})
		if err != nil {
			t.Fatal(err)
		}
		c := guideCandidateFilters(f)
		if c.ProductType != tc.typ || c.Keyword != tc.anchor {
			t.Fatalf("%q: %+v", tc.text, c)
		}
		sql, args := guideSQL(c)
		if c.ProductType == "手册" {
			for i, want := range []string{"手册", "说明书", "口袋书", "指南", "教程", "指南针"} {
				if len(args) <= i || args[i] != want {
					t.Fatalf("%q: %s, %v", tc.text, sql, args)
				}
			}
			if strings.Count(sql, "LOCATE(?,p.name)>0") < 5 || !strings.Contains(sql, "LOCATE(?,p.name)=0") {
				t.Fatalf("missing manual title scope: %s", sql)
			}
		}
		if tc.anchor != "" {
			if !strings.Contains(sql, "LOCATE(?,p.description)>0") || len(args) < 3 || args[len(args)-1] != tc.anchor {
				t.Fatalf("missing lexical anchor %q: %s, %v", tc.anchor, sql, args)
			}
		}
	}
}
