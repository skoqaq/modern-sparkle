package main

import (
	"net"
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
	if !listenerOwnedByCurrentProcess(port) {
		t.Fatalf("expected current process to own listener on port %d (pid %d)", port, os.Getpid())
	}
}

func TestWaitForControllerRejectsNonLoopback(t *testing.T) {
	err := waitForController("192.0.2.1:9090", "s", 100*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "loopback") {
		t.Fatalf("expected non-loopback rejection, got %v", err)
	}
}
