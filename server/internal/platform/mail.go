package platform

import (
	"errors"
	"fmt"
	"net"
	"net/smtp"
	"strings"
	"time"
)

// TestMail is restricted to the local Compose sink and synthetic recipients.
func TestMail(recipient, subject, value string) error {
	addr := Required("SMTP_ADDR")
	from := Required("SMTP_FROM")
	if Required("SMTP_TEST_ONLY") != "true" || addr != "mailpit:1025" || !strings.HasSuffix(recipient, ".test") || strings.ContainsAny(recipient+from+subject, "\r\n") {
		return errors.New("test mail policy")
	}
	conn, err := net.DialTimeout("tcp", addr, 3*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	if err = conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	client, err := smtp.NewClient(conn, "mailpit")
	if err != nil {
		return err
	}
	defer client.Close()
	if err = client.Mail(from); err != nil {
		return err
	}
	if err = client.Rcpt(recipient); err != nil {
		return err
	}
	w, err := client.Data()
	if err != nil {
		return err
	}
	if _, err = fmt.Fprintf(w, "From: %s\r\nTo: %s\r\nSubject: %s\r\n\r\n%s\r\n", from, recipient, subject, value); err != nil {
		return err
	}
	return w.Close()
}
