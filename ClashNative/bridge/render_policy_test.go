package main

import (
	"errors"
	"strings"
	"testing"
)

func TestRenderDnsPolicyAndIpv6Sync(t *testing.T) {
	e := &Engine{endpoint: "127.0.0.1:19090", secret: "s"}

	// Bare profile + TUN: minimal fallback DNS, gvisor, fake-ip, ipv6 sync.
	bare := map[string]any{"proxies": []any{}}
	app := map[string]any{
		"tun":  map[string]any{"enable": true},
		"ipv6": true,
	}
	out, err := e.render(bare, app)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := decodeMapping(out)
	if err != nil {
		t.Fatal(err)
	}
	tun, _ := cfg["tun"].(map[string]any)
	if scalar(tun, "stack") != "gvisor" {
		t.Fatalf("stack=%v", tun["stack"])
	}
	dns, _ := cfg["dns"].(map[string]any)
	if dns["enable"] != true || scalar(dns, "enhanced-mode") != "fake-ip" || dns["ipv6"] != true {
		t.Fatalf("unexpected dns: %v", dns)
	}
	if _, ok := dns["proxy-server-nameserver"]; !ok {
		t.Fatalf("missing proxy-server-nameserver: %v", dns)
	}

	// Existing profile dns under TUN must be preserved (only missing keys filled).
	prof := map[string]any{
		"proxies": []any{},
		"dns": map[string]any{
			"enable":        true,
			"enhanced-mode": "redir-host",
			"nameserver":    []any{"https://1.1.1.1/dns-query"},
			"fallback":      []any{"https://8.8.8.8/dns-query"},
			"fake-ip-filter": []any{
				"*.corp",
			},
		},
	}
	app2 := map[string]any{
		"tun":        map[string]any{"enable": true, "stack": "system"},
		"ipv6":       true,
		"tunOptions": map[string]any{"stack": "mixed"},
	}
	out, err = e.render(prof, app2)
	if err != nil {
		t.Fatal(err)
	}
	cfg, _ = decodeMapping(out)
	dns, _ = cfg["dns"].(map[string]any)
	if dns["enhanced-mode"] != "redir-host" {
		t.Fatalf("enhanced-mode overwritten: %v", dns)
	}
	ns, _ := dns["nameserver"].([]any)
	if len(ns) != 1 || ns[0] != "https://1.1.1.1/dns-query" {
		t.Fatalf("nameserver overwritten: %v", dns["nameserver"])
	}
	filter, _ := dns["fake-ip-filter"].([]any)
	if len(filter) != 1 || filter[0] != "*.corp" {
		t.Fatalf("fake-ip-filter overwritten: %v", dns["fake-ip-filter"])
	}
	if dns["ipv6"] != true {
		t.Fatalf("dns.ipv6 not synced: %v", dns["ipv6"])
	}
	tun, _ = cfg["tun"].(map[string]any)
	if scalar(tun, "stack") != "mixed" {
		t.Fatalf("explicit tunOptions override lost: %v", tun["stack"])
	}

	// Top-level ipv6=false must sync to dns.ipv6=false.
	app3 := map[string]any{"ipv6": false}
	out, err = e.render(prof, app3)
	if err != nil {
		t.Fatal(err)
	}
	cfg, _ = decodeMapping(out)
	dns, _ = cfg["dns"].(map[string]any)
	if dns["ipv6"] != false {
		t.Fatalf("dns.ipv6 should mirror false: %v", dns["ipv6"])
	}
}

func TestMixedPortConflictHelpers(t *testing.T) {
	if !isMixedPortConflict(errors.New("mixed port 7890 is already in use")) {
		t.Fatal("conflict not classified")
	}
	if !isMixedPortConflict(errors.New("Mihomo could not listen on mixed port 7890")) {
		t.Fatal("timeout not classified")
	}
	if isMixedPortConflict(errors.New("controller port 9090 is already in use")) {
		t.Fatal("controller error misclassified")
	}
	b, err := setYAMLMixedPort([]byte("mixed-port: 7890\nproxies: []\n"), 19999)
	if err != nil || !strings.Contains(string(b), "mixed-port: 19999") {
		t.Fatalf("patch failed: %v %s", err, b)
	}
}
