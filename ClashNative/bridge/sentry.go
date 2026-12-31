package main

import (
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/getsentry/sentry-go"
)

var (
	defaultSentryDSN = ""
	defaultSentryEnv = "development"

	sentryURLUserinfoRe = regexp.MustCompile(`(https?://)[^/@\s]+@`)
	sentryURLQueryRe    = regexp.MustCompile(`(https?://[^\s?#]+)\?[^\s#]*`)
	sentrySecretKVRe    = regexp.MustCompile(`(?i)\b(secret|token|password|license_key|authorization)=([^&\s;"']+)`)
)

func scrubSentryString(s string) string {
	if s == "" {
		return s
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		s = strings.ReplaceAll(s, home, "~")
		slashed := strings.ReplaceAll(home, `\`, `/`)
		if slashed != home {
			s = strings.ReplaceAll(s, slashed, "~")
		}
	}
	s = sentryURLUserinfoRe.ReplaceAllString(s, "${1}[REDACTED]@")
	s = sentryURLQueryRe.ReplaceAllString(s, "${1}?[REDACTED]")
	s = sentrySecretKVRe.ReplaceAllString(s, "${1}=[REDACTED]")
	return s
}

func scrubSentryEvent(event *sentry.Event) *sentry.Event {
	if event == nil {
		return nil
	}
	event.Message = scrubSentryString(event.Message)
	event.Transaction = scrubSentryString(event.Transaction)
	for i := range event.Exception {
		event.Exception[i].Value = scrubSentryString(event.Exception[i].Value)
	}
	for i := range event.Breadcrumbs {
		b := event.Breadcrumbs[i]
		if b == nil {
			continue
		}
		b.Message = scrubSentryString(b.Message)
		for k, v := range b.Data {
			if str, ok := v.(string); ok {
				b.Data[k] = scrubSentryString(str)
			}
		}
	}
	return event
}

func initSentry() func() {
	dsn := os.Getenv("SENTRY_DSN")
	if dsn == "" {
		dsn = defaultSentryDSN
	}
	if dsn == "" {
		return func() {}
	}
	env := os.Getenv("SENTRY_ENVIRONMENT")
	if env == "" {
		env = defaultSentryEnv
	}
	sampleRate := 1.0
	if env == "production" {
		sampleRate = 0.1
	}
	err := sentry.Init(sentry.ClientOptions{
		Dsn:                   dsn,
		Release:               "cfw-native-bridge@2027.01.002",
		Environment:           env,
		EnableTracing:         true,
		TracesSampleRate:      sampleRate,
		BeforeSend:            func(event *sentry.Event, _ *sentry.EventHint) *sentry.Event { return scrubSentryEvent(event) },
		BeforeSendTransaction: func(event *sentry.Event, _ *sentry.EventHint) *sentry.Event { return scrubSentryEvent(event) },
	})
	if err != nil {
		return func() {}
	}
	return func() {
		sentry.Flush(2 * time.Second)
	}
}
