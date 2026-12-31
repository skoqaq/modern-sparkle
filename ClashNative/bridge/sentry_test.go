package main

import (
	"os"
	"strings"
	"testing"

	"github.com/getsentry/sentry-go"
)

func TestScrubSentryString(t *testing.T) {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		t.Fatalf("UserHomeDir failed: %v", err)
	}
	raw := "fetch https://user:pass@example.com/sub?token=abc123&flag=1 failed secret=topsecret license_key=mmkey path=" + home + "/.config/clash"
	got := scrubSentryString(raw)

	for _, forbidden := range []string{"user:pass", "abc123", "topsecret", "mmkey", home} {
		if strings.Contains(got, forbidden) {
			t.Errorf("scrubbed string still contains %q: %s", forbidden, got)
		}
	}
	for _, want := range []string{"[REDACTED]", "~"} {
		if !strings.Contains(got, want) {
			t.Errorf("scrubbed string missing %q: %s", want, got)
		}
	}
}

func TestScrubSentryEvent(t *testing.T) {
	ev := &sentry.Event{
		Message:     "boom https://a:b@host.test/api?token=xyz",
		Transaction: "GET https://host.test/sub?key=123",
		Exception:   []sentry.Exception{{Value: "password=hunter2"}},
		Breadcrumbs: []*sentry.Breadcrumb{
			{
				Message: "download token=secret99",
				Data:    map[string]any{"url": "https://sub.test/p?auth=999", "code": 500},
			},
		},
	}
	out := scrubSentryEvent(ev)
	if out == nil {
		t.Fatal("expected non-nil event")
	}
	if strings.Contains(out.Message, "a:b") || strings.Contains(out.Message, "xyz") {
		t.Errorf("message not scrubbed: %s", out.Message)
	}
	if strings.Contains(out.Transaction, "key=123") {
		t.Errorf("transaction not scrubbed: %s", out.Transaction)
	}
	if strings.Contains(out.Exception[0].Value, "hunter2") {
		t.Errorf("exception not scrubbed: %s", out.Exception[0].Value)
	}
	if strings.Contains(out.Breadcrumbs[0].Message, "secret99") {
		t.Errorf("breadcrumb message not scrubbed: %s", out.Breadcrumbs[0].Message)
	}
	if urlVal, _ := out.Breadcrumbs[0].Data["url"].(string); strings.Contains(urlVal, "auth=999") {
		t.Errorf("breadcrumb data url not scrubbed: %s", urlVal)
	}
	if code, _ := out.Breadcrumbs[0].Data["code"].(int); code != 500 {
		t.Errorf("non-string breadcrumb data altered: %v", out.Breadcrumbs[0].Data["code"])
	}
}
