package httpapi

import "testing"

func TestReviewBoundary(t *testing.T) {
	for _, role := range []string{"admin", "commerce", ""} {
		if _, err := accountSchema(role); err == nil {
			t.Fatal("unexpected review scope")
		}
	}
	if contact.ReplaceAllString("review person@example.test 13800000000", "***") != "review *** ***" {
		t.Fatal("unexpected projection")
	}
}
