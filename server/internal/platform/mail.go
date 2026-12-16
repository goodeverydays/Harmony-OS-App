package platform

import (
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/mail"
	"net/smtp"
	"os"
	"strings"
	"time"
)

func bareAddress(s string) bool {
	if strings.ContainsAny(s, "\r\n") {
		return false
	}
	a, e := mail.ParseAddress(s)
	return e == nil && a.Name == "" && a.Address == s
}

// SendMail defaults to the local test sink. Real delivery must explicitly
// require authenticated TLS; never fall back to cleartext.
func TestMail(recipient, subject, value string) error {
	addr, from := os.Getenv("SMTP_ADDR"), os.Getenv("SMTP_FROM")
	if os.Getenv("SMTP_TEST_ONLY") != "true" || addr != "mailpit:1025" ||
		!strings.HasSuffix(recipient, ".test") || !bareAddress(recipient) ||
		!bareAddress(from) || strings.ContainsAny(subject, "\r\n") {
		return errors.New("test mail policy")
	}
	return deliverMail(addr, "mailpit", "", "", "", from, recipient, subject, value)
}

func SendMail(recipient, subject, value string) error {
	addr, from := os.Getenv("SMTP_ADDR"), os.Getenv("SMTP_FROM")
	if !bareAddress(recipient) || !bareAddress(from) || strings.ContainsAny(subject, "\r\n") {
		return errors.New("mail address policy")
	}
	mode := os.Getenv("SMTP_TEST_ONLY")
	if mode == "true" || mode == "" {
		if addr != "mailpit:1025" || !strings.HasSuffix(recipient, ".test") {
			return errors.New("test mail policy")
		}
		return deliverMail(addr, "mailpit", "", "", "", from, recipient, subject, value)
	}
	if mode != "false" {
		return errors.New("mail mode not configured")
	}
	host, _, e := net.SplitHostPort(addr)
	user, pass, tlsMode := os.Getenv("SMTP_USERNAME"), os.Getenv("SMTP_PASSWORD"), os.Getenv("SMTP_TLS_MODE")
	if e != nil || host == "" || addr == "mailpit:1025" || user == "" || pass == "" || (tlsMode != "starttls" && tlsMode != "implicit") {
		return errors.New("real SMTP configuration incomplete")
	}
	return deliverMail(addr, host, user, pass, tlsMode, from, recipient, subject, value)
}
func deliverMail(addr, host, user, pass, tlsMode, from, to, subject, value string) error {
	d := &net.Dialer{Timeout: 3 * time.Second}
	var conn net.Conn
	var e error
	cfg := &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12}
	if tlsMode == "implicit" {
		conn, e = tls.DialWithDialer(d, "tcp", addr, cfg)
	} else {
		conn, e = d.Dial("tcp", addr)
	}
	if e != nil {
		return e
	}
	defer conn.Close()
	if e = conn.SetDeadline(time.Now().Add(5 * time.Second)); e != nil {
		return e
	}
	c, e := smtp.NewClient(conn, host)
	if e != nil {
		return e
	}
	defer c.Close()
	if tlsMode == "starttls" {
		if ok, _ := c.Extension("STARTTLS"); !ok {
			return errors.New("server did not offer STARTTLS")
		}
		if e = c.StartTLS(cfg); e != nil {
			return e
		}
	}
	if user != "" {
		if e = c.Auth(smtp.PlainAuth("", user, pass, host)); e != nil {
			return e
		}
	}
	if e = c.Mail(from); e != nil {
		return e
	}
	if e = c.Rcpt(to); e != nil {
		return e
	}
	w, e := c.Data()
	if e != nil {
		return e
	}
	if _, e = fmt.Fprintf(w, "From: %s\r\nTo: %s\r\nSubject: %s\r\n\r\n%s\r\n", from, to, subject, value); e != nil {
		return e
	}
	if e = w.Close(); e != nil {
		return e
	}
	return c.Quit()
}
