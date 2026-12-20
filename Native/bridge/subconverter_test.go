package main

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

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
