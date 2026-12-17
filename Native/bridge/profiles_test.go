package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestImportCFW(t *testing.T) {
	root := t.TempDir()
	custom := filepath.Join(root, "订阅 profiles")
	os.Mkdir(custom, 0700)
	os.WriteFile(filepath.Join(root, "cfw-settings.yaml"), []byte("profilePath: '订阅 profiles'\n"), 0600)
	os.WriteFile(filepath.Join(custom, "list.yml"), []byte("files:\n  - {time: 123.yml, name: Example, url: 'https://example.invalid', interval: 12, subInfo: {expire: 1924922096}, selected: [{name: group, now: direct}]}\nindex: 0\ncustom: preserve\n"), 0600)
	for _, name := range []string{"123.yml", "123.base.yml", "123.change.yml"} {
		os.WriteFile(filepath.Join(custom, name), []byte("rules: [MATCH,DIRECT]"), 0600)
	}
	dest := filepath.Join(t.TempDir(), "profiles")
	_, err := importLegacy(root, dest)
	if err != nil {
		t.Fatal(err)
	}
	got, err := readCatalog(dest)
	if err != nil || got.Index != 0 || got.Files[0].Sub["expire"] != 1924922096 || got.Files[0].More["selected"] == nil || got.More["custom"] != "preserve" {
		t.Fatalf("%+v: %v", got, err)
	}
	if _, err = os.Stat(filepath.Join(dest, "123.change.yml")); err != nil {
		t.Fatal(err)
	}
}

func TestFetchProfileResilienceAndHeaders(t *testing.T) {
	var seenUA, seenProxyHeader string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenUA = r.Header.Get("User-Agent")
		seenProxyHeader = r.Header.Get("X-CFW-Proxy")
		switch r.URL.Path {
		case "/empty":
			w.WriteHeader(http.StatusOK)
		case "/bom-invalid":
			w.Header().Set("Content-Disposition", `attachment; filename="MyProfile.yml; broken`)
			w.Header().Set("Profile-Update-Interval", "99999")
			w.Write([]byte("\xEF\xBB\xBFproxies: []\n# bad utf8: \xff\xfe\nrules: [MATCH,DIRECT]\n"))
		default:
			w.Write([]byte("proxies: []\nrules: [MATCH,DIRECT]\n"))
		}
	}))
	defer srv.Close()

	// Default UA must be clash.meta
	if _, _, err := fetchProfile(Profile{URL: srv.URL + "/ok"}); err != nil {
		t.Fatal(err)
	}
	if seenUA != "clash.meta" {
		t.Fatalf("expected default UA clash.meta, got %q", seenUA)
	}

	// Per-profile lowercase user-agent + X-CFW-Proxy: direct (stripped before upstream)
	p := Profile{
		URL:  srv.URL + "/ok",
		More: map[string]any{"headers": "user-agent: CustomMeta/1.0\nX-CFW-Proxy: direct"},
	}
	if _, _, err := fetchProfile(p); err != nil {
		t.Fatal(err)
	}
	if seenUA != "CustomMeta/1.0" || seenProxyHeader != "" {
		t.Fatalf("got UA=%q proxyHdr=%q", seenUA, seenProxyHeader)
	}

	// Empty 200 OK must return error instead of overwriting existing profile
	if _, _, err := fetchProfile(Profile{URL: srv.URL + "/empty"}); err == nil {
		t.Fatal("expected empty 200 OK response to fail")
	}

	// UTF-8 BOM + invalid UTF-8 + malformed Content-Disposition + clamped interval
	got, b, err := fetchProfile(Profile{URL: srv.URL + "/bom-invalid"})
	if err != nil {
		t.Fatalf("expected BOM/invalid UTF-8 subscription to import: %v", err)
	}
	if got.Interval != 8760 || got.Name == "" {
		t.Fatalf("unexpected metadata: %+v", got)
	}
	if _, err := decodeMapping(b); err != nil {
		t.Fatal(err)
	}
}
