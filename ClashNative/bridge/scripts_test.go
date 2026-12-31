package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestValidateScriptURLBlocksSSRF(t *testing.T) {
	blocked := []string{
		"http://localhost/api",
		"http://LOCALHOST:8080/",
		"http://sub.localhost/",
		"http://127.0.0.1/",
		"http://127.0.0.2:9090/",
		"http://10.0.0.1/",
		"http://172.16.0.1/",
		"http://192.168.1.1/",
		"http://169.254.169.254/latest/meta-data/",
		"http://100.64.0.1/",
		"http://0.0.0.0/",
		"http://[::1]/",
		"http://[::ffff:127.0.0.1]/",
		"http://[::ffff:169.254.169.254]/",
		"http://[::ffff:10.0.0.1]/",
		"http://[fc00::1]/",
		"http://[fd12:3456:789a::1]/",
		"http://[fe80::1]/",
		"file:///etc/passwd",
	}
	for _, u := range blocked {
		if _, err := validateScriptURL(u); err == nil {
			t.Errorf("expected SSRF URL %q to be blocked", u)
		}
	}
	allowed := []string{
		"https://example.com/sub",
		"http://1.1.1.1/",
		"https://[2606:4700:4700::1111]/",
	}
	for _, u := range allowed {
		if _, err := validateScriptURL(u); err != nil {
			t.Errorf("expected public URL %q to be allowed, got: %v", u, err)
		}
	}
}

func TestScriptHTTPClientBlocksRedirectAndLoopback(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1:1/secret", http.StatusFound)
	}))
	defer srv.Close()

	client := newScriptHTTPClient()
	// CheckRedirect itself must block redirect targets pointing to loopback.
	req, _ := http.NewRequest("GET", "http://127.0.0.1:1/secret", nil)
	if err := client.CheckRedirect(req, []*http.Request{}); err == nil {
		t.Fatal("expected CheckRedirect to block loopback target")
	}
	// DialContext must block direct connection to the loopback test server.
	if _, err := client.Get(srv.URL); err == nil {
		t.Fatal("expected script HTTP client to block loopback httptest server")
	}

	// End-to-end via JS axios.get helper.
	_, err := script(t.TempDir(), "test", `module.exports.run = async (_, { axios }) => axios.get("http://127.0.0.1:1/");`, "run", nil)
	if err == nil {
		t.Fatal("expected JS axios.get to block loopback")
	}
}
