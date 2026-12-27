package main

import (
	"archive/zip"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestBackupExportImportRoundtrip(t *testing.T) {
	root := t.TempDir()
	profiles := filepath.Join(root, "profiles")
	if err := os.MkdirAll(profiles, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(profiles, "111.yml"), []byte("port: 17890\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	app := &App{
		root:     root,
		profiles: profiles,
		settings: map[string]any{"mixed-port": 17890, "unified-delay": true},
		catalog: Catalog{
			Files: []Profile{{Time: "111.yml", Name: "Test"}},
			Index: 0,
		},
	}
	app.engine = Engine{endpoint: "127.0.0.1:0"}

	archive, err := app.exportBackup()
	if err != nil {
		t.Fatalf("exportBackup: %v", err)
	}

	app.settings = map[string]any{}
	app.catalog = Catalog{Files: []Profile{}, Index: -1}
	_ = os.Remove(filepath.Join(profiles, "111.yml"))

	if err := app.importBackup(archive); err != nil {
		t.Fatalf("importBackup: %v", err)
	}
	if got := app.settings["mixed-port"]; got != 17890 {
		t.Fatalf("expected mixed-port 17890, got %v", got)
	}
	if len(app.catalog.Files) != 1 || app.catalog.Files[0].Time != "111.yml" {
		t.Fatalf("unexpected catalog: %+v", app.catalog)
	}
	if _, err := os.Stat(filepath.Join(profiles, "111.yml")); err != nil {
		t.Fatalf("missing restored profile: %v", err)
	}
}

func TestBackupImportCrossProductAndZipSlip(t *testing.T) {
	for _, tc := range []struct {
		app    string
		source string
	}{
		{"clashmodern", ""},
		{"cfw-backup", "clashmodern"},
		{"cfw-backup", "clashelectron"},
	} {
		root := t.TempDir()
		profiles := filepath.Join(root, "profiles")
		if err := os.MkdirAll(profiles, 0o700); err != nil {
			t.Fatal(err)
		}
		zipPath := filepath.Join(root, "compat.zip")
		f, err := os.Create(zipPath)
		if err != nil {
			t.Fatal(err)
		}
		zw := zip.NewWriter(f)
		m, _ := json.Marshal(backupManifest{App: tc.app, Source: tc.source, Format: 1, Profiles: 1})
		_ = writeZipBytes(zw, backupManifestFile, m)
		_ = writeZipBytes(zw, backupSettingsFile, []byte("mixed-port: 17891\nunknown-future-key: 1\n"))
		_ = writeZipBytes(zw, backupCatalogFile, []byte("files:\n  - time: 222.yml\n    name: Cross\nindex: 0\n"))
		_ = writeZipBytes(zw, "profiles/222.yml", []byte("port: 17891\n"))
		_ = writeZipBytes(zw, "profiles/../escape.yml", []byte("bad"))
		if err := zw.Close(); err != nil {
			t.Fatal(err)
		}
		_ = f.Close()

		app := &App{
			root:     root,
			profiles: profiles,
			settings: map[string]any{},
			catalog:  Catalog{Files: []Profile{}, Index: -1},
			engine:   Engine{endpoint: "127.0.0.1:0"},
		}
		if err := app.importBackup(zipPath); err != nil {
			t.Fatalf("%s/%s importBackup: %v", tc.app, tc.source, err)
		}
		if _, err := os.Stat(filepath.Join(root, "escape.yml")); !os.IsNotExist(err) {
			t.Fatalf("zip-slip entry should have been rejected")
		}
		if _, ok := app.settings["unknown-future-key"]; ok {
			t.Fatalf("unknown key should have been skipped")
		}
		if len(app.catalog.Files) != 1 || app.catalog.Files[0].Time != "222.yml" {
			t.Fatalf("unexpected catalog: %+v", app.catalog)
		}
	}
}
