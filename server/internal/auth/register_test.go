package auth

import (
	"golang.org/x/crypto/bcrypt"
	"strings"
	"testing"
)

func TestInputs(t *testing.T) {
	if email, err := Email(" A.B+1@Example.TEST "); err != nil || email != "a.b+1@example.test" {
		t.Fatal("normalization")
	}
	for _, invalid := range []string{"", "user", "a@local", "<a@example.test>", "a@-bad.test", "名@example.test", "a@example.test\r\nBcc: x@example.test"} {
		if _, err := Email(invalid); err == nil {
			t.Error("invalid email accepted")
		}
	}
	boundary := strings.Repeat("字", 24)
	if !ValidPassword(boundary) || ValidPassword(boundary+"x") || ValidPassword("short") {
		t.Fatal("byte length boundary")
	}
	if _, err := bcrypt.GenerateFromPassword([]byte(boundary+"x"), bcrypt.MinCost); err != bcrypt.ErrPasswordTooLong {
		t.Fatal("bcrypt limit")
	}
}
