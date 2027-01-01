package main

import (
	"archive/zip"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestBackupImportPrunesByCatalogNotZipAlone(t *testing.T) {
	root := t.TempDir()
	profiles := filepath.Join(root, "profiles")
	if err := os.MkdirAll(profiles, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(profiles, "kept.yml"), []byte("port: 1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(profiles, "stale.yml"), []byte("port: 2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	app := &App{
		root:     root,
		profiles: profiles,
		settings: map[string]any{"mixed-port": 17890},
		catalog: Catalog{
			Files: []Profile{
				{Time: "kept.yml", Name: "Kept"},
				{Time: "stale.yml", Name: "Stale"},
			},
			Index: 0,
		},
	}
	app.engine = Engine{endpoint: "127.0.0.1:0"}

	zipPath := filepath.Join(root, "partial.zip")
	zf, err := os.Create(zipPath)
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(zf)
	manifest, _ := json.Marshal(backupManifest{App: "cfw-backup", Source: "clashnative", Format: 1, Profiles: 2})
	_ = writeZipBytes(zw, backupManifestFile, manifest)
	_ = writeZipBytes(zw, backupSettingsFile, []byte("mixed-port: 17891\n"))
	_ = writeZipBytes(zw, backupCatalogFile, []byte("files:\n  - time: kept.yml\n    name: Kept\n  - time: listed.yml\n    name: Listed\nindex: 0\n"))
	_ = writeZipBytes(zw, "profiles/kept.yml", []byte("port: 9\n"))
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := zf.Close(); err != nil {
		t.Fatal(err)
	}
	if err := app.importBackup(zipPath); err != nil {
		t.Fatalf("importBackup: %v", err)
	}
	if got, err := os.ReadFile(filepath.Join(profiles, "kept.yml")); err != nil || string(got) != "port: 9\n" {
		t.Fatalf("kept.yml: %v %q", err, got)
	}
	if _, err := os.Stat(filepath.Join(profiles, "listed.yml")); !os.IsNotExist(err) {
		t.Fatalf("listed.yml should be absent: %v", err)
	}
	if _, err := os.Stat(filepath.Join(profiles, "stale.yml")); !os.IsNotExist(err) {
		t.Fatalf("stale.yml should be pruned: %v", err)
	}
}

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

func makeBackupZip(t *testing.T, fn func(*zip.Writer)) string {
	t.Helper()
	zipPath := filepath.Join(t.TempDir(), "backup.zip")
	f, err := os.Create(zipPath)
	if err != nil {
		t.Fatal(err)
	}
	zw := zip.NewWriter(f)
	fn(zw)
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	return zipPath
}

func TestBackupImportRejectsZipBombAndInvalidEntries(t *testing.T) {
	newApp := func(t *testing.T) *App {
		t.Helper()
		root := t.TempDir()
		profiles := filepath.Join(root, "profiles")
		if err := os.MkdirAll(profiles, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(profiles, "existing.yml"), []byte("port: 7890\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		return &App{
			root:     root,
			profiles: profiles,
			settings: map[string]any{"mixed-port": 7890},
			catalog:  Catalog{Files: []Profile{{Time: "existing.yml", Name: "Keep"}}, Index: 0},
			engine:   Engine{endpoint: "127.0.0.1:0"},
		}
	}

	validManifest, _ := json.Marshal(backupManifest{App: "cfw-backup", Source: "clashnative", Format: 1, Profiles: 1})

	// 1. Entry count exceeding maxBackupEntries.
	app := newApp(t)
	bombZip := makeBackupZip(t, func(zw *zip.Writer) {
		for i := 0; i <= maxBackupEntries; i++ {
			_ = writeZipBytes(zw, fmt.Sprintf("profiles/p%d.yml", i), []byte("a"))
		}
	})
	if err := app.importBackup(bombZip); err == nil {
		t.Fatal("expected zip with too many entries to fail")
	}

	// 2. profiles/list.yml, .base, .change overwrite rejection.
	for _, bad := range []string{"profiles/list.yml", "profiles/foo.base", "profiles/foo.change", "profiles/foo.base.yml", "profiles/foo.change.yml"} {
		app = newApp(t)
		z := makeBackupZip(t, func(zw *zip.Writer) {
			_ = writeZipBytes(zw, backupManifestFile, validManifest)
			_ = writeZipBytes(zw, backupSettingsFile, []byte("mixed-port: 17891\n"))
			_ = writeZipBytes(zw, backupCatalogFile, []byte("files:\n  - time: ok.yml\n    name: OK\nindex: 0\n"))
			_ = writeZipBytes(zw, bad, []byte("evil: true\n"))
		})
		if err := app.importBackup(z); err == nil {
			t.Fatalf("expected %s to be rejected", bad)
		}
		if _, err := os.Stat(filepath.Join(app.profiles, "existing.yml")); err != nil {
			t.Fatalf("existing profile removed after rejected %s: %v", bad, err)
		}
	}

	// 3. time: ../../x traversal rejection in list.yml.
	app = newApp(t)
	traversalZip := makeBackupZip(t, func(zw *zip.Writer) {
		_ = writeZipBytes(zw, backupManifestFile, validManifest)
		_ = writeZipBytes(zw, backupSettingsFile, []byte("mixed-port: 17891\n"))
		_ = writeZipBytes(zw, backupCatalogFile, []byte("files:\n  - time: '../../x'\n    name: Bad\nindex: 0\n"))
	})
	if err := app.importBackup(traversalZip); err == nil {
		t.Fatal("expected traversal time in catalog to be rejected")
	}
	if _, err := os.Stat(filepath.Join(app.profiles, "existing.yml")); err != nil {
		t.Fatalf("existing profile removed after traversal failure: %v", err)
	}

	// 4. Symlink entry rejection.
	app = newApp(t)
	symlinkZip := makeBackupZip(t, func(zw *zip.Writer) {
		hdr := &zip.FileHeader{Name: "profiles/link.yml"}
		hdr.SetMode(os.ModeSymlink | 0o777)
		w, err := zw.CreateHeader(hdr)
		if err == nil {
			_, _ = w.Write([]byte("/etc/passwd"))
		}
	})
	if err := app.importBackup(symlinkZip); err == nil || !strings.Contains(err.Error(), "symlink") {
		t.Fatalf("expected symlink entry to be rejected, got: %v", err)
	}

	// 5. Failed-write preservation: directory colliding with target filename causes atomicFile rename failure.
	app = newApp(t)
	if err := os.Mkdir(filepath.Join(app.profiles, "collide.yml"), 0o700); err != nil {
		t.Fatal(err)
	}
	failZip := makeBackupZip(t, func(zw *zip.Writer) {
		_ = writeZipBytes(zw, backupManifestFile, validManifest)
		_ = writeZipBytes(zw, backupSettingsFile, []byte("mixed-port: 17891\n"))
		_ = writeZipBytes(zw, backupCatalogFile, []byte("files:\n  - time: collide.yml\n    name: Collide\nindex: 0\n"))
		_ = writeZipBytes(zw, "profiles/collide.yml", []byte("port: 17891\n"))
	})
	if err := app.importBackup(failZip); err == nil {
		t.Fatal("expected import collision to fail")
	}
	if data, err := os.ReadFile(filepath.Join(app.profiles, "existing.yml")); err != nil || string(data) != "port: 7890\n" {
		t.Fatalf("existing profile was not preserved after failed import: %v %q", err, string(data))
	}

	// 6. Export file permissions on Unix.
	if runtime.GOOS != "windows" {
		app = newApp(t)
		out, err := app.exportBackup()
		if err != nil {
			t.Fatal(err)
		}
		info, err := os.Stat(out)
		if err != nil {
			t.Fatal(err)
		}
		if mode := info.Mode().Perm(); mode != 0o600 {
			t.Fatalf("expected backup mode 0600, got %o", mode)
		}
	}
}

func patchZipCDUncompressedSize(raw []byte, name string, size uint32) ([]byte, bool) {
	if len(raw) < 22 {
		return raw, false
	}
	eocd := -1
	minPos := 0
	if len(raw) > 65557 {
		minPos = len(raw) - 65557
	}
	for i := len(raw) - 22; i >= minPos; i-- {
		if binary.LittleEndian.Uint32(raw[i:]) == 0x06054b50 {
			eocd = i
			break
		}
	}
	if eocd < 0 {
		return raw, false
	}
	total := int(binary.LittleEndian.Uint16(raw[eocd+10:]))
	pos := int(binary.LittleEndian.Uint32(raw[eocd+16:]))
	out := append([]byte(nil), raw...)
	for i := 0; i < total; i++ {
		if pos+46 > len(out) || binary.LittleEndian.Uint32(out[pos:]) != 0x02014b50 {
			return raw, false
		}
		nameLen := int(binary.LittleEndian.Uint16(out[pos+28:]))
		extraLen := int(binary.LittleEndian.Uint16(out[pos+30:]))
		commentLen := int(binary.LittleEndian.Uint16(out[pos+32:]))
		if pos+46+nameLen > len(out) {
			return raw, false
		}
		entryName := string(out[pos+46 : pos+46+nameLen])
		if entryName == name {
			binary.LittleEndian.PutUint32(out[pos+24:], size)
			localOff := int(binary.LittleEndian.Uint32(out[pos+42:]))
			if localOff+26 <= len(out) && binary.LittleEndian.Uint32(out[localOff:]) == 0x04034b50 {
				binary.LittleEndian.PutUint32(out[localOff+22:], size)
			}
			return out, true
		}
		pos += 46 + nameLen + extraLen + commentLen
	}
	return raw, false
}

func TestBackupImportRejectsDeclaredSizeBounds(t *testing.T) {
	newApp := func(t *testing.T) *App {
		t.Helper()
		root := t.TempDir()
		profiles := filepath.Join(root, "profiles")
		if err := os.MkdirAll(profiles, 0o700); err != nil {
			t.Fatal(err)
		}
		return &App{
			root:     root,
			profiles: profiles,
			settings: map[string]any{},
			catalog:  Catalog{Files: []Profile{}, Index: -1},
			engine:   Engine{endpoint: "127.0.0.1:0"},
		}
	}

	// Declared per-entry size > 64 MiB, tiny payload.
	zipPath := makeBackupZip(t, func(zw *zip.Writer) {
		_ = writeZipBytes(zw, "profiles/big.yml", []byte("x"))
	})
	raw, err := os.ReadFile(zipPath)
	if err != nil {
		t.Fatal(err)
	}
	raw, ok := patchZipCDUncompressedSize(raw, "profiles/big.yml", uint32(maxBackupEntrySize+1))
	if !ok {
		t.Fatal("failed to patch per-entry uncompressed size")
	}
	if err := os.WriteFile(zipPath, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := newApp(t).importBackup(zipPath); err == nil || !strings.Contains(err.Error(), "size limit") {
		t.Fatalf("expected per-entry size limit error, got: %v", err)
	}

	// Three entries declaring 50 MiB each (> 128 MiB total), tiny payloads.
	totalZip := makeBackupZip(t, func(zw *zip.Writer) {
		_ = writeZipBytes(zw, "a.yml", []byte("1"))
		_ = writeZipBytes(zw, "b.yml", []byte("2"))
		_ = writeZipBytes(zw, "c.yml", []byte("3"))
	})
	raw, err = os.ReadFile(totalZip)
	if err != nil {
		t.Fatal(err)
	}
	chunk := uint32(50 << 20)
	for _, name := range []string{"a.yml", "b.yml", "c.yml"} {
		var ok bool
		raw, ok = patchZipCDUncompressedSize(raw, name, chunk)
		if !ok {
			t.Fatalf("failed to patch %s", name)
		}
	}
	if err := os.WriteFile(totalZip, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := newApp(t).importBackup(totalZip); err == nil || !strings.Contains(err.Error(), "total uncompressed") {
		t.Fatalf("expected total size limit error, got: %v", err)
	}
}

func TestBackupImportDirtyYAMLCatalog(t *testing.T) {
	root := t.TempDir()
	profiles := filepath.Join(root, "profiles")
	if err := os.MkdirAll(profiles, 0o700); err != nil {
		t.Fatal(err)
	}
	manifest, _ := json.Marshal(backupManifest{App: "cfw-backup", Source: "clashelectron", Format: 1, Profiles: 1})
	catalog := append([]byte{0xEF, 0xBB, 0xBF}, []byte("files:\n  - time: 222.yml\n    name: 'N\x00\u008fX'\nindex: 0\n")...)
	settings := append([]byte{0xEF, 0xBB, 0xBF}, []byte("mixed-port: 17891\n")...)
	zipPath := makeBackupZip(t, func(zw *zip.Writer) {
		_ = writeZipBytes(zw, backupManifestFile, manifest)
		_ = writeZipBytes(zw, backupSettingsFile, settings)
		_ = writeZipBytes(zw, backupCatalogFile, catalog)
		_ = writeZipBytes(zw, "profiles/222.yml", []byte("port: 17891\n"))
	})
	app := &App{
		root:     root,
		profiles: profiles,
		settings: map[string]any{},
		catalog:  Catalog{Files: []Profile{}, Index: -1},
		engine:   Engine{endpoint: "127.0.0.1:0"},
	}
	if err := app.importBackup(zipPath); err != nil {
		t.Fatalf("dirty YAML catalog should import: %v", err)
	}
	if len(app.catalog.Files) != 1 || app.catalog.Files[0].Time != "222.yml" || app.catalog.Files[0].Name != "NX" {
		t.Fatalf("unexpected catalog after dirty import: %+v", app.catalog)
	}
}
