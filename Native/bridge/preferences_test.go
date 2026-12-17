package main

import (
	"crypto/tls"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSettingsCoverageAndOldValues(t *testing.T) {
	want := []string{"Security", "General", "Appearance", "System Proxy", "Mixin", "Proxies", "Connections", "Providers", "Outbound", "Child Processes", "Profiles", "Logs", "Actions", "Shortcuts", "CFW Editor", "Cache"}
	if len(catalogue) != len(want) {
		t.Fatalf("got %d groups", len(catalogue))
	}
	for i, key := range want {
		if catalogue[i].En != key {
			t.Fatal(catalogue[i].En, key)
		}
	}
	old := map[string]any{"theme": "dark", "mixed-port": 12345, "language": "zh-CN", "serviceMode": true}
	applyDefaults(old, false)
	if old["theme"] != "dark" || old["logPreloadLineCount"] != 30 || old["language"] != "zh-CN" {
		t.Fatal("migration")
	}
	applyDefaults(old, true)
	if old["mixed-port"] != 12345 || old["serviceMode"] != true || old["theme"] != "light" || old["language"] != "zh-CN" {
		t.Fatal("reset")
	}
	if _, e := validatePreference("language", "zh-CN"); e != nil {
		t.Fatal(e)
	}
	if _, e := validatePreference("language", "fr"); e == nil {
		t.Fatal("unsupported language accepted")
	}
	for k, p := range preferences {
		if _, has := old[k]; !has || p.Type == "action" {
			continue
		}
		if _, e := validatePreference(k, old[k]); e != nil {
			t.Fatalf("%s: %v", k, e)
		}
	}
	if _, e := validatePreference("latencyTimeout", -1); e == nil {
		t.Fatal("invalid timeout accepted")
	}
}
func TestSubscriptionPreferencesAndParser(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Local-Test") != "example" {
			http.Error(w, "header", 403)
			return
		}
		w.Write([]byte("proxies: []\nrules: [MATCH,DIRECT]\n"))
	}))
	defer server.Close()
	path := server.URL + "/profile"
	opt := downloadOptions{root: t.TempDir(), unsafe: "urls: [" + path + "]", headers: "headers: {X-Local-Test: example}", parsers: "parsers:\n  - reg: /profile$\n    yaml:\n      prepend-rules: [test]\n      commands: ['rules.1+another']\n  - reg: /profile$\n    code: 'module.exports.parse=(raw,{yaml})=>{const c=yaml.parse(raw);c.port=9999;return yaml.stringify(c)}'"}
	_, b, e := fetchProfile(Profile{URL: path}, opt)
	if e != nil {
		t.Fatal(e)
	}
	m, e := decodeMapping(b)
	if e != nil || m["port"] != 9999 || m["rules"].([]any)[1] != "another" {
		t.Fatal(string(b), e)
	}
	req, _ := http.NewRequest("GET", path, nil)
	c := http.Client{}
	if e = opt.configure(&c, req, path); e != nil {
		t.Fatal(e)
	}
	tr := c.Transport.(subscriptionTransport)
	if tr.allowed[server.URL+"/other"] || tr.insecure.TLSClientConfig.MinVersion > tls.VersionTLS13 {
		t.Fatal("scope")
	}
}
func TestNativeJSAndUIOnlySetting(t *testing.T) {
	root := t.TempDir()
	a := App{root: root, settings: map[string]any{"mixed-port": 7890}}
	applyDefaults(a.settings, false)
	if err := a.setPreference("fontFamily", "MiSans"); err != nil {
		t.Fatal(err)
	}
	m, err := readMapping(filepath.Join(root, "settings.yaml"))
	if err != nil || m["fontFamily"] != "MiSans" {
		t.Fatal(err)
	}
	e := Engine{home: root}
	if err = e.setup(); err != nil {
		t.Fatal(err)
	}
	m["mixinType"] = "JavaScript"
	m["mixinEnabled"] = true
	m["mixinJsText"] = "module.exports.parse=({content,name},{yaml})=>{let c=yaml.parse(content);c.find=name;return yaml.stringify(c)}"
	b, err := e.render(map[string]any{"test": 1}, m, Profile{Name: "Fixture"})
	if err != nil || !strings.Contains(string(b), "find: Fixture") {
		t.Fatal(string(b), err)
	}
	if err = os.WriteFile(filepath.Join(root, "test.js"), []byte("module.exports.run=async()=> 'ready'"), 0600); err != nil {
		t.Fatal(err)
	}
	a.settings["trayScriptPath"] = filepath.Join(root, "test.js")
	if got, e := a.runTray(); e != nil || got != "ready" {
		t.Fatal(got, e)
	}
	v, err := a.dispatch("preferences-schema", Args{})
	if err != nil || !json.Valid(v.(json.RawMessage)) {
		t.Fatal(err)
	}
}
