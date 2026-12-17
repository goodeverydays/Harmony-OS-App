package httpapi

import (
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestGuidePlan(t *testing.T) {
	for _, tc := range []struct {
		input        guideInput
		focus, scene string
		cap          int64
		cheap        bool
	}{
		{guideInput{Query: "帮我找 200元以内的无线鼠标，要有货，优先便宜", Budget: "190.25"}, "无线鼠标", "", 19025, true},
		{guideInput{Query: "１００元以下的商品", Semantic: true}, "", "", 10000, false},
		{guideInput{Query: "推荐100元以下所有商品", Cheapest: true}, "", "", 10000, true},
		{guideInput{Query: "200鼠标", Budget: "5000"}, "鼠标", "", 20000, false},
		{guideInput{Query: "预算８９．９０，骑行用的水壶"}, "水壶", "骑行", 8990, false},
		{guideInput{Query: "适合图书馆用的鼠标"}, "鼠标", "图书馆", 0, false},
		{guideInput{Query: "围巾，适合冬季通勤"}, "围巾", "冬季通勤", 0, false},
		{guideInput{Query: "¥35.50 USB-C"}, "usb-c", "", 3550, false},
		{guideInput{Query: "低于100元"}, "", "", 9999, false},
		{guideInput{Query: "低于100元", Budget: "80"}, "", "", 8000, false},
		{guideInput{Query: "14英寸背包"}, "英寸背包", "", 0, false},
		{guideInput{Query: "2.4G无线鼠标"}, "无线鼠标", "", 0, false},
		{guideInput{Category: "户外", Budget: "150"}, "", "", 15000, false},
	} {
		p, err := parseGuide(tc.input)
		if err != nil || p.focus != tc.focus || p.scene != tc.scene || p.MaxCents != tc.cap || p.Cheapest != tc.cheap || p.focus == "" && p.semantic {
			t.Errorf("%+v: got %+v (%v)", tc.input, p, err)
		}
	}
	for _, in := range []guideInput{{}, {Budget: "3.141"}, {Budget: "0"}, {Query: "50元到100元"}, {Query: "30至150元"}, {Query: "不低于300元"}, {Query: "100元以上"}, {Query: "-5元"}, {Query: "不要"}, {Query: "150元内，无法识别或者其他商品"}, {Query: strings.Repeat("a", 161)}} {
		if _, err := parseGuide(in); err == nil {
			t.Errorf("accepted %+v", in)
		}
	}
}

func TestGuideSQLConstraintsBeforeLimit(t *testing.T) {
	p, err := parseGuide(guideInput{Query: "徒步 防水外套，不要红色", Category: "a' b", Budget: "80.50", Cheapest: true})
	if err != nil {
		t.Fatal(err)
	}
	q, args := guideSQL(p, nil)
	for _, guard := range []string{"s.status='active'", "p.status='listed'", "p.stock>0", "p.price_cents<=?", "p.category=?", "LOCATE(?,LOWER(p.name))=0", "p.price_cents ASC,p.id DESC", "LIMIT 96"} {
		if !strings.Contains(q, guard) {
			t.Fatal(q)
		}
	}
	if strings.Count(q, "?") != len(args) || strings.Contains(q, "a'") || strings.Contains(q, "红色") || strings.Contains(q, "外套") || args[0] != p.Category || args[1] != int64(8050) || args[2] != "红色" {
		t.Fatalf("%q %+v", q, args)
	}
	q, args = guideSQL(p, []int64{11, 27})
	if !strings.Contains(q, "p.id IN (?,?)") || !strings.Contains(q, "LIMIT 24") || strings.Count(q, "?") != len(args) {
		t.Fatal(q, args)
	}
}

// Product vocabulary is deliberately confined to fixtures. These exercise
// the same shortlist for rules, degraded mode and vector ranking.
func TestGuideRelevance(t *testing.T) {
	items := []product{
		{ID: 1, Name: "静音无线鼠标", Description: "图书馆办公 低噪 蓝牙"},
		{ID: 2, Name: "静音鼠标垫", Description: "搭配鼠标"},
		{ID: 3, Name: "点阵笔记本", Description: "图书馆自习"},
		{ID: 4, Name: "快干运动毛巾"},
		{ID: 5, Name: "磁吸白板"},
		{ID: 6, Name: "Docker 部署手册", Category: "图书阅读", Description: "部署操作速查"},
		{ID: 7, Name: "Linux 命令口袋书", Category: "图书阅读"},
		{ID: 8, Name: "轻量钛水壶", Description: "骑行防漏"},
		{ID: 9, Name: "水壶架", Description: "骑行配件"},
		{ID: 10, Name: "Linux 操作使用指南", Description: "命令行操作手册"},
		{ID: 11, Name: "防水登山外套", Description: "红色 徒步"},
		{ID: 12, Name: "防水运动外套", Description: "蓝色 徒步"},
		{ID: 13, Name: "镜头清洁笔"},
		{ID: 14, Name: "镜头清洁笔套"},
		{ID: 15, Name: "原木咖啡滤杯"},
		{ID: 16, Name: "H20X"},
		{ID: 17, Name: "H20"},
		{ID: 18, Name: "岩峰徒步头灯", Description: "夜间登山照明，防雨"},
	}
	for _, c := range []struct {
		query string
		want  []int64
	}{
		{"100元以内适合图书馆用的鼠标", []int64{1}},
		{"100元以内的静音鼠标", []int64{1}},
		{"鼠标垫", []int64{2}},
		{"Linux 的 操作手册", []int64{10}},
		{"骑行用的水壶", []int64{8}},
		{"徒步 防水外套，不要红色", []int64{12}},
		{"清洁笔", []int64{13}},
		{"咖啡滤杯", []int64{15}},
		{"H20", []int64{17}},
		{"潜水减压舱", []int64{}},
		{"电动削皮器", []int64{}},
		{"机械鼠标", []int64{}},
		{"找适合雨天夜间登山用的徒步头灯", []int64{18}},
		{"想找适合夜间用的徒步头灯", []int64{18}},
	} {
		p, err := parseGuide(guideInput{Query: c.query, Semantic: true})
		if err != nil {
			t.Fatal(c.query, err)
		}
		got := []int64{}
		for _, item := range p.shortlist(items) {
			got = append(got, item.ID)
		}
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %v, want %v", c.query, got, c.want)
		}
	}
	p, _ := parseGuide(guideInput{Query: "操作手册", Semantic: true})
	if list := p.shortlist(items[:9]); len(list) != 1 || list[0].ID != 6 {
		t.Fatal(list)
	}
	if list := p.shortlist(append(items[:5:5], items[6:9]...)); len(list) != 0 {
		t.Fatalf("unrelated fillers: %+v", list)
	}
}

func TestGuidePrivacyAndFreshness(t *testing.T) {
	for _, q := range []string{"a＠example.test", "收纳盒 138-1234-5678", "微信 abc", "手机号码 ０９２９１２３４５６"} {
		p, err := parseGuide(guideInput{Query: q, Semantic: true})
		if err == nil && p.semantic {
			t.Errorf("would send contact-like query %q", q)
		}
	}
	items := []product{{ID: 1, Name: "A", Price: 1000}, {ID: 2, Name: "B", Price: 500}, {ID: 3, Name: "C", Revision: 2, Price: 2000}}
	stale := items[2]
	stale.Revision = 1
	ranks := freshGuideRanks(&semanticGuide{}, []product{{ID: 42}, stale, items[0], items[1]}, items)
	if len(ranks) != 2 || ranks[0].ID != 1 || ranks[1].ID != 2 {
		t.Fatal(ranks)
	}
	out, mode := guideResult(items, ranks, true)
	if mode != "semantic" || len(out) != 3 || out[0].ID != 2 || out[2].ID != 3 {
		t.Fatal(mode, out)
	}
	if out, mode = guideResult(items, []product{{ID: 4242}}, false); mode != "rules" || len(out) != 3 {
		t.Fatal(mode, out)
	}
}

func TestGuideRouteRequiresBuyer(t *testing.T) {
	r := gin.New()
	(&market{}).routes(r.Group("/api/v1"), api{})
	req := httptest.NewRequest(http.MethodPost, "/api/v1/buyer/guide", strings.NewReader(`{"query":"test","semantic":true}`))
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatal(w.Code)
	}
}
