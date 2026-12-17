package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestRefreshConflictRecovery(t *testing.T) {
	file := filepath.Join(t.TempDir(), "123.yml")
	base := []byte("name: office\nport: 80\nregion: east\n")
	local := []byte("name: local\nport: 80\nregion: east\n")
	remote := []byte("name: office\nport: 80\nregion: south\n")
	_, changes, err := subscriptionChanges("edit", file, base, local)
	if err != nil {
		t.Fatal(err)
	}
	if err = commitChanges(changes); err != nil {
		t.Fatal(err)
	}
	merged, changes, err := subscriptionChanges("refresh", file, local, remote)
	if err != nil || !bytes.Contains(merged, []byte("name: local")) || !bytes.Contains(merged, []byte("region: south")) {
		t.Fatalf("merge %q: %v", merged, err)
	}
	if err = commitChanges(changes); err != nil {
		t.Fatal(err)
	}
	if _, _, err = subscriptionChanges("refresh", file, merged, []byte("name: upstream\nport: 80\nregion: south\n")); err == nil {
		t.Fatal("expected conflict")
	}
	edit, err := os.ReadFile(companion(file, ".change"))
	if err != nil || !bytes.Contains(edit, []byte("<<<<<<<")) {
		t.Fatalf("conflict copy: %s %v", edit, err)
	}
}
