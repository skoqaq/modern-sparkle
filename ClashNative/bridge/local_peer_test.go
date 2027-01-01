package main

import (
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
)

func TestParseListenerTables(t *testing.T) {
	netstat := "  TCP    127.0.0.1:62412        0.0.0.0:0              LISTENING       60236\r\n" +
		"  TCP    127.0.0.1:62412        127.0.0.1:55555        ESTABLISHED     60236\r\n" +
		"  TCP    127.0.0.1:62413        0.0.0.0:0              LISTENING       42\r\n"
	if got := parseNetstatListenerPIDS(netstat, 62412); len(got) != 1 || got[0] != 60236 {
		t.Fatalf("unexpected netstat pids: %v", got)
	}
	if got := parseNetstatListenerPIDS(netstat, 62499); len(got) != 0 {
		t.Fatalf("unexpected netstat pids for unused port: %v", got)
	}
	proc := "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n" +
		"   0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 12345 1 0 100 0 0 10 0\n" +
		"   1: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 99999 1 0 100 0 0 10 0\n" +
		"   2: 0100007F:1F91 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 54321 1 0 100 0 0 10 0\n"
	inodes := parseProcNetTcpListenerInodes(proc, 8080)
	if len(inodes) != 1 || !inodes["12345"] {
		t.Fatalf("unexpected proc inodes: %v", inodes)
	}
}

func TestListenerOwnershipUsesOSSocketTable(t *testing.T) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	pids, err := loopbackListenerPIDs(port)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, pid := range pids {
		if pid == os.Getpid() {
			found = true
		}
	}
	if !found {
		t.Fatalf("expected current pid %d in listener owners %v", os.Getpid(), pids)
	}
	if err := ensureListenerOwnedByPID(port, os.Getpid()); err != nil {
		t.Fatalf("expected ownership by current pid: %v", err)
	}
	wrong := os.Getpid() + 100000
	if err := ensureListenerOwnedByPID(port, wrong); err == nil {
		t.Fatal("expected ownership check to reject wrong pid")
	}
}

func TestRequestRejectsUntrustedPeerWithoutSendingSecret(t *testing.T) {
	hits := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		if r.Header.Get("Authorization") != "" {
			t.Errorf("secret sent to unverified peer")
		}
		_, _ = w.Write([]byte(`{"version":"v1"}`))
	}))
	defer srv.Close()
	endpoint := strings.TrimPrefix(srv.URL, "http://")
	e := Engine{endpoint: endpoint, secret: "s3cret"}
	if _, err := e.request("GET", "/version", nil); err == nil {
		t.Fatal("expected unverified request to fail closed")
	}
	if hits != 0 {
		t.Fatalf("request reached unverified server (%d hits)", hits)
	}
}

func TestFixedControllerPortConflictIsClear(t *testing.T) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	e := Engine{endpoint: "127.0.0.1:" + strconv.Itoa(port), randomController: false}
	_, err = e.prepareEndpoint("", []byte("external-controller: 127.0.0.1:"+strconv.Itoa(port)+"\n"))
	var conflict *controllerPortConflictError
	if !errors.As(err, &conflict) || !strings.Contains(err.Error(), "already in use") {
		t.Fatalf("expected clear fixed-port conflict, got %v", err)
	}
	e2 := Engine{endpoint: "127.0.0.1:" + strconv.Itoa(port), randomController: true}
	if _, err := e2.prepareEndpoint("", []byte("external-controller: 127.0.0.1:"+strconv.Itoa(port)+"\n")); err != nil {
		t.Fatalf("random mode should pick another port: %v", err)
	}
	if e2.endpoint == e.endpoint {
		t.Fatalf("random mode kept conflicted endpoint %s", e2.endpoint)
	}
}

func TestSetupDefaultsToRandomControllerPort(t *testing.T) {
	e := Engine{}
	if err := e.setup(); err != nil {
		t.Fatal(err)
	}
	if !e.randomController || !strings.HasPrefix(e.endpoint, "127.0.0.1:") || e.endpoint == "127.0.0.1:9090" {
		t.Fatalf("expected random loopback endpoint, got %s (random=%v)", e.endpoint, e.randomController)
	}
	if e.secret == "" {
		t.Fatal("expected generated controller secret")
	}
	e2 := Engine{}
	if err := e2.setup(map[string]any{"randomControllerPort": false}); err != nil {
		t.Fatal(err)
	}
	if e2.endpoint != "127.0.0.1:9090" || e2.randomController {
		t.Fatalf("expected fixed 9090 compatibility, got %s (random=%v)", e2.endpoint, e2.randomController)
	}
}

func TestRequestDoesNotFollowRedirectsWithSecret(t *testing.T) {
	targetHits := 0
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		targetHits++
		if r.Header.Get("Authorization") != "" {
			t.Errorf("secret replayed to redirect target")
		}
		_, _ = w.Write([]byte(`{}`))
	}))
	defer target.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "" {
			t.Errorf("expected bearer on the original request")
		}
		http.Redirect(w, r, target.URL+"/steal", http.StatusFound)
	}))
	defer srv.Close()
	e := Engine{
		endpoint: strings.TrimPrefix(srv.URL, "http://"),
		secret:   "redirect-secret",
	}
	// httptest's listener belongs to this process, so managed-mode ownership
	// verification passes and we exercise the HTTP layer itself.
	e.markTrusted(e.endpoint, e.secret, os.Getpid(), true)
	_, err := e.request("GET", "/version", nil)
	if err == nil {
		t.Fatal("expected 3xx to fail closed")
	}
	if targetHits != 0 {
		t.Fatalf("redirect target was contacted %d times", targetHits)
	}
	// Trust must be dropped after the 401/redirect failure so the next call
	// re-verifies ownership.
	if _, err := e.request("GET", "/version", nil); !errors.Is(err, errPeerUnverified) {
		t.Fatalf("expected trust reset after failure, got %v", err)
	}
}

func TestRequestErrorsNeverCarryTheSecret(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte("unauthorized body"))
	}))
	defer srv.Close()
	e := Engine{endpoint: strings.TrimPrefix(srv.URL, "http://"), secret: "leak-me-not"}
	e.markTrusted(e.endpoint, e.secret, os.Getpid(), true)
	_, err := e.request("GET", "/version", nil)
	if err == nil {
		t.Fatal("expected error")
	}
	if strings.Contains(err.Error(), "leak-me-not") {
		t.Fatalf("error carries the secret: %v", err)
	}
}

func TestSubconverterAuthenticateClassifications(t *testing.T) {
	client := http.Client{Transport: localTransport}
	mk := func(handler http.HandlerFunc) (*httptest.Server, func()) {
		srv := httptest.NewServer(handler)
		return srv, srv.Close
	}
	// Correct token.
	srv, closeFn := mk(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.RawQuery, "token=good") {
			_, _ = w.Write([]byte("done"))
			return
		}
		http.Error(w, "forbidden", http.StatusForbidden)
	})
	ok, retryable, err := subconverterAuthenticate(client, portOf(srv.URL), "good")
	closeFn()
	if !ok || retryable || err != nil {
		t.Fatalf("expected ok handshake, got ok=%v retryable=%v err=%v", ok, retryable, err)
	}
	// Wrong / missing token.
	for _, token := range []string{"wrong", ""} {
		srv, closeFn := mk(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, "forbidden", http.StatusForbidden)
		})
		ok, retryable, err := subconverterAuthenticate(client, portOf(srv.URL), token)
		closeFn()
		if ok || retryable || err == nil {
			t.Fatalf("token %q: expected rejection, got ok=%v retryable=%v err=%v", token, ok, retryable, err)
		}
		if strings.Contains(err.Error(), token) && token != "" {
			t.Fatalf("error carries the token: %v", err)
		}
	}
	// Impostor answering 200 "done": the handshake alone cannot tell, which is
	// why callers gate it behind listener-PID ownership and re-verify after.
	srv, closeFn = mk(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("done"))
	})
	ok, _, err = subconverterAuthenticate(client, portOf(srv.URL), "anything")
	closeFn()
	if !ok {
		t.Fatalf("expected 200-done classification, got ok=%v err=%v", ok, err)
	}
}

func portOf(serverURL string) int {
	_, p, _ := net.SplitHostPort(strings.TrimPrefix(serverURL, "http://"))
	port, _ := strconv.Atoi(p)
	return port
}
