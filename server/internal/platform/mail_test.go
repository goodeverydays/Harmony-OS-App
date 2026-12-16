package platform

import "testing"

func TestMailRejectsBeforeDial(t *testing.T) {
	t.Setenv("SMTP_ADDR", "mailpit:1025")
	t.Setenv("SMTP_FROM", "mall@example.test")
	t.Setenv("SMTP_TEST_ONLY", "true")
	if e := SendMail("real@example.com", "test", "123456"); e == nil || e.Error() != "test mail policy" {
		t.Fatalf("missing test policy: %v", e)
	}
	if e := SendMail("fake@example.test", "test\r\nBcc: other@example.test", "123456"); e == nil || e.Error() != "mail address policy" {
		t.Fatalf("missing header guard: %v", e)
	}
	t.Setenv("SMTP_TEST_ONLY", "false")
	t.Setenv("SMTP_ADDR", "smtp.example.test:587")
	t.Setenv("SMTP_USERNAME", "synthetic")
	t.Setenv("SMTP_PASSWORD", "synthetic")
	t.Setenv("SMTP_TLS_MODE", "plain")
	if e := SendMail("fake@example.test", "test", "123456"); e == nil || e.Error() != "real SMTP configuration incomplete" {
		t.Fatalf("missing TLS guard: %v", e)
	}
}
