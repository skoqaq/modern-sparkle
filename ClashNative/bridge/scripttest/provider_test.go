package scripttest

import (
	"os"
	"path/filepath"
	"testing"

	"go.starlark.net/starlark"
)

func TestProviderPathContainment(t *testing.T) {
	root := t.TempDir()
	home := filepath.Join(root, "home")
	if err := os.MkdirAll(filepath.Join(home, "ruleset"), 0o755); err != nil {
		t.Fatal(err)
	}
	outside := filepath.Join(root, "secret.yaml")
	if err := os.WriteFile(outside, []byte("payload:\n  - example.com\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	inside := filepath.Join(home, "ruleset", "ok.yaml")
	if err := os.WriteFile(inside, []byte("payload:\n  - example.com\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	req := starlark.NewDict(1)
	_ = req.SetKey(starlark.String("host"), starlark.String("example.com"))

	for _, bad := range []string{"../secret.yaml", outside} {
		p := Provider{Type: "file", Behavior: "domain", Path: bad}
		if matched, err := p.matches(home, req); err == nil || matched {
			t.Fatalf("expected rejection for %q, got matched=%v err=%v", bad, matched, err)
		}
	}

	ok := Provider{Type: "file", Behavior: "domain", Path: filepath.Join("ruleset", "ok.yaml")}
	if matched, err := ok.matches(home, req); err != nil || !matched {
		t.Fatalf("expected inside provider to match, got matched=%v err=%v", matched, err)
	}
}
