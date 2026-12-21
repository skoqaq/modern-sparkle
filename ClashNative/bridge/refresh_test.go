package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestScheduledRefreshUsesCatalogHeaders(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Catalog-Test") != "fixture" {
			w.WriteHeader(403)
			return
		}
		w.Write([]byte("mode: rule\n"))
	}))
	defer server.Close()
	dir := t.TempDir()
	p := Profile{Time: "123.yml", Name: "office", URL: server.URL, Interval: 2, More: map[string]any{"headers": "X-Catalog-Test: fixture"}}
	path := filepath.Join(dir, p.Time)
	if err := os.WriteFile(path, []byte("mode: direct\n"), 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	old := now.Add(-3 * time.Hour)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	a := App{profiles: dir, catalog: Catalog{Index: 0, Files: []Profile{{Time: "local.yml"}, p}}}
	attempts := map[string]time.Time{}
	ch := make(chan subscriptionResult, 1)
	a.scheduleRefresh(now, attempts, ch)
	select {
	case r := <-ch:
		if r.err != nil {
			t.Fatal(r.err)
		}
		a.finishRefresh(r, attempts, now)
	case <-time.After(3 * time.Second):
		t.Fatal("update did not run")
	}
	got, e := os.ReadFile(path)
	if e != nil || string(got) != "mode: rule\n" {
		t.Fatal(string(got), e)
	}
	if !due(Profile{More: map[string]any{"cron": "* * * * *"}}, now, now) {
		t.Fatal("cron not matched")
	}
}
