package httpapi

import (
	"reflect"
	"strings"
	"testing"
)

func TestGuideRecallUsesOnlyFreshHardEligibleFingerprints(t *testing.T) {
	s := &semanticGuide{provider: "https://embedding.example.test", model: "fixture", dimensions: 32}
	allowed := product{ID: 11, Name: "无线灯", Description: "合成商品", Revision: 4}
	changed := product{ID: 12, Name: "合成灯", Description: "更新的资料", Revision: 5}
	tainted := product{ID: 13, Name: "公开名称", Description: "联系方式 test@example.test"}
	stale := changed
	stale.Revision--
	hits := []guidePoint{
		{ID: 14, Payload: map[string]string{"signature": "not in the authoritative rows"}},
		{ID: 12, Payload: map[string]string{"signature": s.pointSignature(stale)}},
		{ID: 13, Payload: map[string]string{"signature": s.pointSignature(tainted)}},
		{ID: 11, Payload: map[string]string{"signature": s.pointSignature(allowed)}},
		{ID: 11, Payload: map[string]string{"signature": s.pointSignature(allowed)}},
	}
	got := s.validateRecall(hits, []product{allowed, changed, tainted})
	if !reflect.DeepEqual(got, []product{allowed}) {
		t.Fatalf("should retain only one eligible, unchanged point: %+v", got)
	}
	if got := mergeGuideRecall([]product{allowed, tainted}, []product{allowed, changed}); !reflect.DeepEqual(got, []product{allowed, changed}) {
		t.Fatalf("merge should dedupe and withhold contact-like products: %+v", got)
	}
	p := guideIdentificationScope(guidePlan{
		guideFilters: guideFilters{MaxCents: 10000, Category: "照明"},
		focus:        "电灯", excluded: []string{"蓝牙"},
	})
	ids := make([]int64, 48)
	for i := range ids {
		ids[i] = int64(i + 1)
	}
	sql, args := guideSQL(p, ids)
	for _, want := range []string{"p.stock>0", "p.category=?", "p.price_cents<=?", "LOWER(p.name))=0", "p.id IN (", "LIMIT 48"} {
		if !strings.Contains(sql, want) {
			t.Fatalf("authoritative candidate query lost %q: %s", want, sql)
		}
	}
	if len(args) != 53 {
		t.Fatal(args)
	}
}

func TestGuideRecallConfigurationIndependentOfLegacyFinalRanking(t *testing.T) {
	for name, val := range map[string]string{
		"GUIDE_AI_ENABLED": "false", "GUIDE_API_BASE": "https://model.example.test/v1",
		"GUIDE_API_KEY": "synthetic", "GUIDE_EMBEDDING_MODEL": "fixture",
		"GUIDE_EMBEDDING_DIMENSIONS": "32", "GUIDE_QDRANT_URL": "http://qdrant:6333",
		"GUIDE_QDRANT_API_KEY": "", "GUIDE_QDRANT_COLLECTION": "legacy_testing",
		"GUIDE_IDENTIFY_QDRANT_COLLECTION": "separate_recall",
	} {
		t.Setenv(name, val)
	}
	t.Setenv("GUIDE_IDENTIFY_QDRANT_ENABLED", "false")
	if guideRecallFromEnv() != nil {
		t.Fatal("must be opt-in")
	}
	t.Setenv("GUIDE_IDENTIFY_QDRANT_ENABLED", "true")
	if s := guideRecallFromEnv(); s == nil || s.collection != "separate_recall" || semanticFromEnv() != nil {
		t.Fatal("recall should not enable legacy final ranking")
	}
	t.Setenv("GUIDE_AI_ENABLED", "true")
	if semanticFromEnv() != nil {
		t.Fatal("recall opt-in must suppress legacy vector-only recommendations")
	}
	t.Setenv("GUIDE_IDENTIFY_QDRANT_COLLECTION", "legacy_testing")
	if guideRecallFromEnv() != nil {
		t.Fatal("recall must have a dedicated collection")
	}
}
