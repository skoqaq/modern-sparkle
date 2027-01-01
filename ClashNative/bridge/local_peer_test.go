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
