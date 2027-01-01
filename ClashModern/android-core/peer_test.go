package main

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func TestAndroidListenerParsersAndOwnership(t *testing.T) {
	netstat := "  TCP    127.0.0.1:62412        0.0.0.0:0              LISTENING       60236\r\n" +
		"  TCP    127.0.0.1:62412        127.0.0.1:55555        ESTABLISHED     60236\r\n"
	if pids := parseNetstatListenerPIDS(netstat, 62412); len(pids) != 1 || pids[0] != 60236 {
		t.Fatalf("unexpected netstat pids: %v", pids)
	}
	proc := "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n" +
		"   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 12345 1 0 100 0 0 10 0\n"
	if inodes := parseProcNetTcpListenerInodes(proc, 8080); len(inodes) != 1 || !inodes["12345"] {
		t.Fatalf("unexpected proc inodes: %v", inodes)
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	ownership := listenerOwnedByCurrentProcess(port)
	if !ownership.owned || !ownership.readable {
		t.Fatalf("expected current process to own readable listener on port %d (pid %d): %+v", port, os.Getpid(), ownership)
	}
}

func TestWaitForControllerRejectsNonLoopback(t *testing.T) {
	err := waitForController("192.0.2.1:9090", "s", 100*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "loopback") {
		t.Fatalf("expected non-loopback rejection, got %v", err)
	}
}

// impostorServer answers every request with HTTP 200, ignoring Authorization.
func impostorServer(t *testing.T, version string, seen *[]string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*seen = append(*seen, r.Header.Get("Authorization"))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"meta": true, "version": version})
	}))
}

func TestWaitForControllerRejectsImpostorServingUnauthenticated(t *testing.T) {
	seen := []string{}
	srv := impostorServer(t, DefaultMihomoVersion, &seen)
	defer srv.Close()
	addr := strings.TrimPrefix(srv.URL, "http://")
	err := waitForController(addr, "android-secret", 400*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "unauthenticated") {
		t.Fatalf("expected impostor rejection, got %v", err)
	}
	if strings.Contains(err.Error(), "android-secret") {
		t.Fatalf("error message leaked the secret: %v", err)
	}
	for _, auth := range seen {
		if auth != "" {
			t.Fatalf("secret sent before the 401 gate: %q", auth)
		}
	}
}

func TestWaitForControllerRejectsWrongToken(t *testing.T) {
	want := "correct-token"
	var wrongSeen bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/version" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		if r.Header.Get("Authorization") == "Bearer "+want {
			wrongSeen = true
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{"meta": true, "version": DefaultMihomoVersion})
			return
		}
		http.Error(w, "forbidden", http.StatusUnauthorized)
	}))
	defer srv.Close()
	addr := strings.TrimPrefix(srv.URL, "http://")
	err := waitForController(addr, "wrong-token", 400*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "rejected secret") {
		t.Fatalf("expected wrong-token rejection, got %v", err)
	}
	if wrongSeen {
		t.Fatal("server accepted the wrong token; test setup broken")
	}
	if strings.Contains(err.Error(), "wrong-token") {
		t.Fatalf("error message leaked the secret: %v", err)
	}
}

func TestWaitForControllerAcceptsCorrectToken(t *testing.T) {
	want := "correct-token"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+want {
			http.Error(w, "forbidden", http.StatusUnauthorized)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"meta": true, "version": DefaultMihomoVersion})
	}))
	defer srv.Close()
	addr := strings.TrimPrefix(srv.URL, "http://")
	if err := waitForController(addr, want, 2*time.Second); err != nil {
		t.Fatalf("expected authenticated acceptance, got %v", err)
	}
}

func TestWaitForControllerNeverSendsTokenToNonAuthPeer(t *testing.T) {
	// A peer that answers 403 to the unauthenticated gate must never see the
	// bearer token (missing-token / hardening path).
	seen := []string{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.Header.Get("Authorization"))
		http.Error(w, "forbidden", http.StatusForbidden)
	}))
	defer srv.Close()
	addr := strings.TrimPrefix(srv.URL, "http://")
	err := waitForController(addr, "must-not-leak", 300*time.Millisecond)
	if err == nil {
		t.Fatal("expected failure against a peer that never demands auth")
	}
	for _, auth := range seen {
		if auth != "" {
			t.Fatalf("bearer sent to a peer that never answered 401: %q", auth)
		}
	}
}

func TestPortConflictErrorMessage(t *testing.T) {
	err := &portConflictError{port: 62412}
	if !strings.HasPrefix(err.Error(), "PORT_CONFLICT: ") || !strings.Contains(err.Error(), "62412") {
		t.Fatalf("unexpected conflict error text: %v", err)
	}
}

func TestUnreadableProcNetSkipsGateButKeepsProbeAuth(t *testing.T) {
	// Simulate the SELinux-restricted device: an impostor that answers 200
	// unauthenticated must still be rejected even when the /proc pre-check
	// is skipped, because the 401 gate + correct-secret + version chain is
	// the trust anchor and never disabled.
	seen := []string{}
	srv := impostorServer(t, DefaultMihomoVersion, &seen)
	defer srv.Close()
	addr := strings.TrimPrefix(srv.URL, "http://")
	err := waitForController(addr, "gate-secret", 400*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "unauthenticated") {
		t.Fatalf("expected impostor rejection with the /proc gate skipped, got %v", err)
	}
	for _, auth := range seen {
		if auth != "" {
			t.Fatalf("bearer sent before the 401 gate: %q", auth)
		}
	}
}
