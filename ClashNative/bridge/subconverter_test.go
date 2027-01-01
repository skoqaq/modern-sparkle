package main

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestBuildSubconverterConvertURL(t *testing.T) {
	got, err := buildSubconverterConvertURL("http://127.0.0.1:25500/sub?", "clash", "https://a.example/sub")
	if err != nil {
		t.Fatal(err)
	}
	if got != "http://127.0.0.1:25500/sub?target=clash&url=https%3A%2F%2Fa.example%2Fsub" {
		t.Fatalf("got %q", got)
	}
	if _, err := buildSubconverterConvertURL("", "clash", "http://x"); err == nil {
		t.Fatal("expected backend error")
	}
}

func TestSubconverterFailureKeepsExistingFiles(t *testing.T) {
	src, home := t.TempDir(), t.TempDir()
	t.Setenv("CFW_SUBCONVERTER_DIR", src)
	name := "subconverter"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	for file, content := range map[string]string{name: "", "pref.toml": "port = 25500"} {
		if err := os.WriteFile(filepath.Join(src, file), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	dir := filepath.Join(home, "subconverter-run")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(dir, "keep")
	if err := os.WriteFile(marker, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	a := &App{root: home}
	if _, err := a.startSubconverter(); err == nil || !strings.Contains(err.Error(), "listen") {
		t.Fatal(err)
	}
	if _, err := os.Stat(marker); err != nil {
		t.Fatal(err)
	}
	if files, err := os.ReadDir(home); err != nil || len(files) != 1 {
		t.Fatalf("leaked working directory: %v %v", files, err)
	}
	if err := copyTree(home, dir); err == nil {
		t.Fatal("allowed recursive copy into source")
	}
}

func TestSubconverterAssetDirExcludesUserWritablePaths(t *testing.T) {
	base := t.TempDir()
	binName := "subconverter"
	if runtime.GOOS == "windows" {
		binName += ".exe"
	}
	writeFake := func(dir string) string {
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		for file, content := range map[string]string{binName: "", "pref.toml": "port = 25500"} {
			if err := os.WriteFile(filepath.Join(dir, file), []byte(content), 0600); err != nil {
				t.Fatal(err)
			}
		}
		return dir
	}

	t.Setenv("CFW_SUBCONVERTER_DIR", "")
	if runtime.GOOS == "windows" {
		t.Setenv("LOCALAPPDATA", base)
		t.Setenv("ProgramFiles", "")
		writeFake(filepath.Join(base, "CFW-Subconverter"))
	} else {
		t.Setenv("HOME", base)
		writeFake(filepath.Join(base, ".local", "share", "cfw-subconverter"))
	}

	bundled := filepath.Join(base, "app", "core", "mihomo")
	a := &App{root: base, bundled: bundled}
	if got := a.subconverterAssetDir(); got != "" {
		t.Fatalf("expected user-writable path to be ignored, got %q", got)
	}

	envDir := writeFake(filepath.Join(base, "explicit"))
	t.Setenv("CFW_SUBCONVERTER_DIR", envDir)
	if got := a.subconverterAssetDir(); got != envDir {
		t.Fatalf("expected CFW_SUBCONVERTER_DIR %q, got %q", envDir, got)
	}
}
