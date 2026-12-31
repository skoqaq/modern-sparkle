package main

import (
	"os"
	"time"

	"github.com/getsentry/sentry-go"
)

var (
	defaultSentryDSN = ""
	defaultSentryEnv = "development"
)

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
		Dsn:              dsn,
		Release:          "cfw-native-bridge@2027.01.001",
		Environment:      env,
		EnableTracing:    true,
		TracesSampleRate: sampleRate,
	})
	if err != nil {
		return func() {}
	}
	return func() {
		sentry.Flush(2 * time.Second)
	}
}
