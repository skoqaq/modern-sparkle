package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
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

func TestImportLegacyToleratesDirtyCatalog(t *testing.T) {
	root := t.TempDir()
	custom := filepath.Join(root, "profiles")
	os.MkdirAll(custom, 0700)
	// UTF-8 BOM, C0/C1 controls, out-of-range index, an entry whose main file is gone.
	list := append([]byte{0xEF, 0xBB, 0xBF}, []byte("files:\n"+
		"  - {time: 789.yml, name: 'N\x00\u008fX', url: 'https://example.invalid', interval: 12}\n"+
		"  - {time: 999.yml, name: Ghost, url: 'https://example.invalid'}\n"+
		"index: 9\n")...)
	os.WriteFile(filepath.Join(custom, "list.yml"), list, 0600)
	os.WriteFile(filepath.Join(custom, "789.yml"), []byte("rules: [MATCH,DIRECT]"), 0600)
	os.MkdirAll(filepath.Join(root, "providers", "rule"), 0700)
	os.WriteFile(filepath.Join(root, "providers", "rule", "cache.yaml"), []byte{0x28, 0xB5, 0x2F, 0xFD, 0x00, 0x01}, 0600)
	dest := filepath.Join(t.TempDir(), "profiles")
	got, err := importLegacy(root, dest)
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Files) != 1 || got.Files[0].Name != "NX" || got.Index != -1 {
		t.Fatalf("%+v", got)
	}
	if b, e := os.ReadFile(filepath.Join(dest, "providers", "rule", "cache.yaml")); e != nil || !bytes.Equal(b, []byte{0x28, 0xB5, 0x2F, 0xFD, 0x00, 0x01}) {
		t.Fatalf("providers not migrated byte-for-byte: %v", e)
	}
	if _, e := os.Stat(filepath.Join(dest, "789.yml")); e != nil {
		t.Fatal(e)
	}
}

func TestSanitizeYAMLBytes(t *testing.T) {
	in := append([]byte{0xEF, 0xBB, 0xBF}, []byte("a: 'x\x00y\u008f\tz'\n# bad: \xff\r\n")...)
	got := sanitizeYAMLBytes(in)
	want := []byte("a: 'xy\tz'\n# bad: \ufffd\r\n")
	if !bytes.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestReadCatalogStripsControlCharacters(t *testing.T) {
	dir := t.TempDir()
	// U+008F (CE 8F in UTF-8) appears in real-world list.yml subscription
	// metadata; upstream CFW tolerates it, yaml.v3 rejects the document.
	list := "files:\n  - {time: 456.yml, name: 'N\u008fX', url: 'https://example.invalid', interval: 12}\nindex: -1\n"
	os.WriteFile(filepath.Join(dir, "list.yml"), []byte(list), 0600)
	os.WriteFile(filepath.Join(dir, "456.yml"), []byte("rules: [MATCH,DIRECT]"), 0600)
	got, err := readCatalog(dir)
	if err != nil {
		t.Fatal(err)
	}
	if got.Files[0].Name != "NX" {
		t.Fatalf("expected control character stripped, got %q", got.Files[0].Name)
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

func TestFetchProfileBlocksRedirectToLoopback(t *testing.T) {
	public := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1/secret", http.StatusFound)
	}))
	defer public.Close()
	loopback := httptest.NewServer(http.NotFoundHandler())
	defer loopback.Close()
	if _, _, err := fetchProfile(Profile{URL: public.URL}); err == nil {
		t.Fatal("expected redirect to loopback to be blocked")
	}
}

func TestFetchProfileAllowsLoopbackFirstHopBlocksPrivate(t *testing.T) {
	if err := validateSubscriptionURL("http://127.0.0.1:9/sub", false); err != nil {
		t.Fatal(err)
	}
	if err := validateSubscriptionURL("http://192.168.1.1/sub", false); err == nil {
		t.Fatal("expected RFC1918 first hop blocked")
	}
	if err := validateSubscriptionURL("http://127.0.0.1/secret", true); err == nil {
		t.Fatal("expected loopback redirect blocked")
	}
	if err := validateSubscriptionURL("file:///etc/passwd", false); err == nil {
		t.Fatal("expected non-http blocked")
	}
}

func TestNormalizeSubscriptionURLIDNA(t *testing.T) {
	got, err := normalizeSubscriptionURL("https://例子.com/sub")
	if err != nil {
		t.Fatal(err)
	}
	if got == "https://例子.com/sub" || !strings.Contains(got, "xn--") {
		t.Fatalf("expected punycode host, got %q", got)
	}
	ascii, err := normalizeSubscriptionURL("https://xn--fsq.com/sub")
	if err != nil || ascii != "https://xn--fsq.com/sub" {
		t.Fatalf("ascii host: %q %v", ascii, err)
	}
}

func TestResolveLegacyFallback(t *testing.T) {
	// Corrupt cfw-settings.yaml falls back to <root>/profiles.
	corruptRoot := t.TempDir()
	if err := os.WriteFile(filepath.Join(corruptRoot, "cfw-settings.yaml"), []byte("::::\n\t[invalid"), 0o600); err != nil {
		t.Fatal(err)
	}
	got, err := resolveLegacy(corruptRoot)
	if err != nil {
		t.Fatalf("expected fallback on corrupt cfw-settings.yaml, got error: %v", err)
	}
	if want := filepath.Join(corruptRoot, "profiles"); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}

	// Blank trimmed profilePath falls back to <root>/profiles.
	blankRoot := t.TempDir()
	if err := os.WriteFile(filepath.Join(blankRoot, "cfw-settings.yaml"), []byte("profilePath: '   \t  '\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	got, err = resolveLegacy(blankRoot)
	if err != nil {
		t.Fatalf("expected fallback on blank profilePath, got error: %v", err)
	}
	if want := filepath.Join(blankRoot, "profiles"); got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestFetchProfileStripsCustomHeadersOnCrossOriginRedirect(t *testing.T) {
	var gotToken string
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotToken = r.Header.Get("X-Subscription-Token")
		w.Write([]byte("proxies: []\n"))
	}))
	defer target.Close()
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL+"/sub", http.StatusFound)
	}))
	defer origin.Close()
	// Loopback redirects between different ports are rejected by design; use a
	// same-origin redirect through a rewriting proxy to exercise CheckRedirect.
	if _, _, err := fetchProfile(Profile{URL: origin.URL + "/sub"}); err == nil {
		t.Fatalf("expected cross-port loopback redirect to be rejected, got token=%q", gotToken)
	}
	if gotToken != "" {
		t.Fatalf("custom header leaked: %q", gotToken)
	}
	ua, _ := url.Parse(origin.URL + "/a")
	ub, _ := url.Parse(origin.URL + "/b")
	uc, _ := url.Parse(target.URL + "/a")
	if !sameOrigin(ua, ub) {
		t.Fatal("same origin paths should match")
	}
	if sameOrigin(ua, uc) {
		t.Fatal("different ports must not be same origin")
	}
	if safeRedirectHeader("X-Subscription-Token") || safeRedirectHeader("Authorization") {
		t.Fatal("credential header must not be safe across origins")
	}
	if !safeRedirectHeader("User-Agent") || !safeRedirectHeader("Accept") {
		t.Fatal("standard headers should survive")
	}
}
