package main

import (
	"os"
	"path/filepath"
	"testing"
)

func testProfiles(t *testing.T, index int, profiles ...Profile) *App {
	t.Helper()
	root := t.TempDir()
	a := &App{
		root: root, profiles: root, catalog: Catalog{Index: index, Files: profiles},
		engine: Engine{home: root, bin: filepath.Join(root, "missing-core")},
	}
	if err := a.save(); err != nil {
		t.Fatal(err)
	}
	return a
}

func TestDeleteInactiveProfile(t *testing.T) {
	for _, index := range []int{-1, 1} {
		a := testProfiles(t, index, Profile{Time: "a.yaml"}, Profile{Time: "b.yml"})
		for _, name := range []string{"a.yaml", "a.yml", "a.base.yml", "a.change.yml"} {
			if err := os.WriteFile(filepath.Join(a.profiles, name), []byte("keep"), 0600); err != nil {
				t.Fatal(err)
			}
		}
		if err := a.deleteProfile(0); err != nil {
			t.Fatal(err)
		}
		cat, err := readCatalog(a.profiles)
		if err != nil || cat.Index != min(index, 0) || len(cat.Files) != 1 || cat.Files[0].Time != "b.yml" {
			t.Fatalf("%+v %v", cat, err)
		}
		for _, name := range []string{"a.yaml", "a.base.yml", "a.change.yml"} {
			if _, err := os.Stat(filepath.Join(a.profiles, name)); !os.IsNotExist(err) {
				t.Fatalf("not removed: %s", name)
			}
		}
		if _, err := os.Stat(filepath.Join(a.profiles, "a.yml")); err != nil {
			t.Fatal(err)
		}
	}
}

func TestDeleteRestoresFilesOnFailure(t *testing.T) {
	a := testProfiles(t, 0, Profile{Time: "a.yml"})
	path := filepath.Join(a.profiles, "a.yml")
	if err := os.WriteFile(path, []byte("rules: []"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := a.deleteProfile(0); err == nil {
		t.Fatal("missing core should prevent switching")
	}
	if err := os.Mkdir(companion(path, ".change"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := a.deleteProfile(0); err == nil {
		t.Fatal("must not remove directories")
	}
	cat, err := readCatalog(a.profiles)
	if err != nil || cat.Index != 0 || len(cat.Files) != 1 || len(a.catalog.Files) != 1 {
		t.Fatalf("%+v %v", cat, err)
	}
	if b, err := os.ReadFile(path); err != nil || string(b) != "rules: []" {
		t.Fatal("lost profile")
	}
	if _, err := os.Stat(filepath.Join(a.root, "runtime.yaml")); !os.IsNotExist(err) {
		t.Fatal("left failed runtime on disk")
	}
}

func TestRejectAliasedProfileNames(t *testing.T) {
	for _, name := range []string{"list.yml", "a.base.yml", "a.change.yml"} {
		a := testProfiles(t, 0, Profile{Time: "a.yml"}, Profile{Time: name})
		if _, err := readCatalog(a.profiles); err == nil {
			t.Fatal("accepted overlapping catalog", name)
		}
	}
}

func TestEditorTracksSubscriptionAndActiveFiles(t *testing.T) {
	a := testProfiles(t, 0, Profile{Time: "other.yml"}, Profile{Time: "s.yml", URL: "https://example.invalid"})
	path := filepath.Join(a.profiles, "s.yml")
	write := func(path, body string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(path, "rules: [active]")
	edit := "proxies: [{name: demo, port: 55}] # keep\nrules: [pending]"
	write(companion(path, ".change"), edit)
	q := Args{ID: "s.yml"}
	result, err := a.profileAction("profile-model", q)
	if err != nil {
		t.Fatal(err)
	}
	model := result.(map[string]any)
	if model["rules"].([]any)[0] != "pending" {
		t.Fatal("ignored editor copy")
	}
	q.Text = model["revision"].(string)
	q.Value = map[string]any{"proxies": []any{map[string]any{"name": "demo", "port": float64(55)}}}
	if _, err := a.profileAction("profile-model-save", q); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(companion(path, ".change")); err != nil || string(b) != edit {
		t.Fatal("rewrote unchanged numeric rows")
	}
	q.Value = map[string]any{"rules": []any{"new"}}
	for _, changed := range []string{companion(path, ".change"), path} {
		write(changed, "rules: [external]")
		if _, err := a.profileAction("profile-model-save", q); err == nil {
			t.Fatal("accepted stale revision", changed)
		}
		write(companion(path, ".change"), edit)
	}
}
