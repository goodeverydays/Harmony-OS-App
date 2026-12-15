package httpapi

import "testing"

func TestProductInputs(t *testing.T) {
	for _, bad := range []string{"", "0", "-1", "NaN", "1.2", "9223372036854775808"} {
		if _, err := parseID(bad); err == nil {
			t.Errorf("accepted invalid ID %q", bad)
		}
	}
	if !validText("数码", 2) || validText("   ", 2) || validText("数码类", 2) {
		t.Fatal("invalid category length")
	}
}
