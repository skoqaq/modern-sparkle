package main

import (
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"go.yaml.in/yaml/v3"
)

func TestGeneralTUNAndTAP(t *testing.T) {
	e := Engine{endpoint: "127.0.0.1:9090", secret: "a /+&#"}
	opts := map[string]any{"stack": "system", "auto-detect-interface": false, "interface-name": "Ethernet",
		"nameserver": []any{"1.1.1.1"}, "fallback": []any{"8.8.8.8"}, "fake-ip-filter": []any{"local.invalid"},
		"dns-hijack": []any{"any:53"}, "auto-redirect": true, "auto-route": true}
	if _, err := validateGeneralOptions("tunOptions", opts); err != nil {
		t.Fatal(err)
	}
	data, err := e.render(map[string]any{"dns": map[string]any{"hosts": true}}, map[string]any{"tun": map[string]any{"enable": true}, "tunOptions": opts})
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err = yaml.Unmarshal(data, &config); err != nil {
		t.Fatal(err)
	}
	tun := config["tun"].(map[string]any)
	dns := config["dns"].(map[string]any)
	if tun["stack"] != "system" || tun["enable"] != true || tun["auto-detect-interface"] != false || config["interface-name"] != "Ethernet" ||
		dns["enhanced-mode"] != "fake-ip" || dns["hosts"] != true || dns["nameserver"].([]any)[0] != "1.1.1.1" || dns["fallback"].([]any)[0] != "8.8.8.8" ||
		dns["fake-ip-filter"].([]any)[0] != "local.invalid" || tun["dns-hijack"].([]any)[0] != "any:53" || (runtime.GOOS == "linux" && tun["auto-redirect"] != true) {
		t.Fatal("TUN preferences lost during rendering")
	}
	if _, err = validateGeneralOptions("tapOptions", map[string]any{"ip": "not-ip", "subnet": "255.255.255.0", "gateway": "10.0.0.0"}); err == nil {
		t.Fatal("invalid TAP address accepted")
	}
	profile := map[string]any{"dns": map[string]any{"enable": true, "listen": "0.0.0.0:53"}}
	if !tapProfile(profile) {
		t.Fatal("legacy TAP profile was missed")
	}
	profile["tun"] = map[string]any{"enable": true}
	if tapProfile(profile) {
		t.Fatal("TAP overlaps active TUN")
	}
	a := App{engine: Engine{endpoint: "127.0.0.1:9090", secret: "a /+&#"}}
	u, err := url.Parse(a.dashboardURL())
	if err != nil {
		t.Fatal(err)
	}
	q, _ := url.ParseQuery(strings.SplitN(u.EscapedFragment(), "?", 2)[1])
	if q.Get("secret") != e.secret || u.RawQuery != "" || q.Get("port") != "9090" || u.Hostname() != "clash.razord.top" {
		t.Fatal("dashboard fragment changed")
	}
}

func TestRepairDoesNotStopBeforeReadingSource(t *testing.T) {
	root := t.TempDir()
	a := &App{root: root, bundled: filepath.Join(root, "missing", "mihomo")}
	a.engine.managed = true
	a.engine.service = func(action, _ string) (string, error) {
		t.Fatalf("unexpected service operation: %s", action)
		return "", nil
	}
	if err := a.repairCore(); !os.IsNotExist(err) {
		t.Fatal(err)
	}
}

func TestRemoveLinkedData(t *testing.T) {
	base := t.TempDir()
	dir := filepath.Join(base, "CFW Native")
	external := t.TempDir()
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(external, "keep")
	if err := os.WriteFile(marker, []byte("profile"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(external, filepath.Join(dir, "profiles")); err != nil {
		t.Skip(err)
	}
	if err := removeUserData(dir); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Fatal("owned directory remains")
	}
	if data, err := os.ReadFile(marker); err != nil || string(data) != "profile" {
		t.Fatal("external subscriptions were touched")
	}
}
