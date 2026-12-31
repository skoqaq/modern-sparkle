package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAgePassphraseRoundtrip(t *testing.T) {
	plaintext := []byte("mixed-port: 17890\nmode: rule\n")
	if isAgeEncrypted(plaintext) {
		t.Fatal("plaintext falsely detected as age encrypted")
	}

	ct, err := encryptAgePassphrase(plaintext, "correct-horse-battery-staple")
	if err != nil {
		t.Fatalf("encryptAgePassphrase: %v", err)
	}
	if !isAgeEncrypted(ct) {
		t.Fatal("ciphertext missing age header")
	}

	got, err := decryptAgePassphrase(ct, "correct-horse-battery-staple")
	if err != nil {
		t.Fatalf("decryptAgePassphrase: %v", err)
	}
	if !bytes.Equal(got, plaintext) {
		t.Fatalf("roundtrip mismatch: got %q, want %q", got, plaintext)
	}

	if _, err := decryptAgePassphrase(ct, "wrong-passphrase"); err == nil {
		t.Fatal("expected wrong passphrase to fail decryption")
	}
	if _, err := encryptAgePassphrase(plaintext, ""); err == nil {
		t.Fatal("expected empty passphrase to fail encryption")
	}
}

func TestAgePQHybridRoundtrip(t *testing.T) {
	id, rec, err := generateAgePQIdentity()
	if err != nil {
		t.Fatalf("generateAgePQIdentity: %v", err)
	}
	if !strings.HasPrefix(rec, "age1pq1") {
		t.Fatalf("expected mlkem768x25519 recipient prefix age1pq1, got %q", rec)
	}
	if !strings.HasPrefix(id, "AGE-SECRET-KEY-PQ-1") {
		t.Fatalf("expected PQ secret key prefix AGE-SECRET-KEY-PQ-1, got %q", id)
	}

	plaintext := []byte("post-quantum backup payload")
	ct, err := encryptAgeRecipient(plaintext, rec)
	if err != nil {
		t.Fatalf("encryptAgeRecipient: %v", err)
	}
	if !isAgeEncrypted(ct) {
		t.Fatal("PQ ciphertext missing age header")
	}

	got, err := decryptAgeIdentity(ct, id)
	if err != nil {
		t.Fatalf("decryptAgeIdentity: %v", err)
	}
	if !bytes.Equal(got, plaintext) {
		t.Fatalf("PQ roundtrip mismatch: got %q, want %q", got, plaintext)
	}

	wrongID, _, err := generateAgePQIdentity()
	if err != nil {
		t.Fatalf("generateAgePQIdentity (wrong): %v", err)
	}
	if _, err := decryptAgeIdentity(ct, wrongID); err == nil {
		t.Fatal("expected wrong PQ identity to fail decryption")
	}
	if _, err := encryptAgeRecipient(plaintext, "not-a-recipient"); err == nil {
		t.Fatal("expected invalid recipient to fail")
	}
	if _, err := decryptAgeIdentity(ct, "not-an-identity"); err == nil {
		t.Fatal("expected invalid identity to fail")
	}
}

func newEncryptedBackupTestApp(t *testing.T) *App {
	t.Helper()
	root := t.TempDir()
	profiles := filepath.Join(root, "profiles")
	if err := os.MkdirAll(profiles, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(profiles, "333.yml"), []byte("port: 17893\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return &App{
		root:     root,
		profiles: profiles,
		settings: map[string]any{"mixed-port": 17893, "unified-delay": true},
		catalog: Catalog{
			Files: []Profile{{Time: "333.yml", Name: "Encrypted"}},
			Index: 0,
		},
		engine: Engine{endpoint: "127.0.0.1:0"},
	}
}

func TestBackupExportImportEncryptedPassphrase(t *testing.T) {
	app := newEncryptedBackupTestApp(t)
	archive, err := app.exportBackupWithOptions(backupExportOptions{Passphrase: "s3cr3t-passphrase"})
	if err != nil {
		t.Fatalf("exportBackupWithOptions(passphrase): %v", err)
	}
	if !strings.HasSuffix(archive, ".zip.age") {
		t.Fatalf("expected .zip.age suffix, got %q", archive)
	}
	raw, err := os.ReadFile(archive)
	if err != nil {
		t.Fatal(err)
	}
	if !isAgeEncrypted(raw) {
		t.Fatal("exported backup missing age header")
	}

	app.settings = map[string]any{}
	app.catalog = Catalog{Files: []Profile{}, Index: -1}
	_ = os.Remove(filepath.Join(app.profiles, "333.yml"))

	if err := app.importBackup(archive); err == nil {
		t.Fatal("expected import without passphrase to fail")
	}
	if err := app.importBackupWithOptions(archive, backupImportOptions{Passphrase: "wrong"}); err == nil {
		t.Fatal("expected import with wrong passphrase to fail")
	}
	if err := app.importBackupWithOptions(archive, backupImportOptions{Passphrase: "s3cr3t-passphrase"}); err != nil {
		t.Fatalf("importBackupWithOptions(passphrase): %v", err)
	}
	if got := app.settings["mixed-port"]; got != 17893 {
		t.Fatalf("expected mixed-port 17893, got %v", got)
	}
	if len(app.catalog.Files) != 1 || app.catalog.Files[0].Time != "333.yml" {
		t.Fatalf("unexpected catalog: %+v", app.catalog)
	}
	if _, err := os.Stat(filepath.Join(app.profiles, "333.yml")); err != nil {
		t.Fatalf("missing restored profile: %v", err)
	}
}

func TestBackupExportImportEncryptedPQ(t *testing.T) {
	id, rec, err := generateAgePQIdentity()
	if err != nil {
		t.Fatal(err)
	}
	wrongID, _, err := generateAgePQIdentity()
	if err != nil {
		t.Fatal(err)
	}

	app := newEncryptedBackupTestApp(t)
	if _, err := app.exportBackupWithOptions(backupExportOptions{Passphrase: "p", Recipient: rec}); err == nil {
		t.Fatal("expected specifying both passphrase and recipient to fail")
	}

	archive, err := app.exportBackupWithOptions(backupExportOptions{Recipient: rec})
	if err != nil {
		t.Fatalf("exportBackupWithOptions(recipient): %v", err)
	}
	if !strings.HasSuffix(archive, ".zip.age") {
		t.Fatalf("expected .zip.age suffix, got %q", archive)
	}

	app.settings = map[string]any{}
	app.catalog = Catalog{Files: []Profile{}, Index: -1}
	_ = os.Remove(filepath.Join(app.profiles, "333.yml"))

	if err := app.importBackupWithOptions(archive, backupImportOptions{Passphrase: "p", Identity: id}); err == nil {
		t.Fatal("expected specifying both passphrase and identity to fail")
	}
	if err := app.importBackupWithOptions(archive, backupImportOptions{Identity: wrongID}); err == nil {
		t.Fatal("expected wrong PQ identity to fail")
	}
	if err := app.importBackupWithOptions(archive, backupImportOptions{Identity: id}); err != nil {
		t.Fatalf("importBackupWithOptions(identity): %v", err)
	}
	if got := app.settings["mixed-port"]; got != 17893 {
		t.Fatalf("expected mixed-port 17893, got %v", got)
	}
	if len(app.catalog.Files) != 1 || app.catalog.Files[0].Time != "333.yml" {
		t.Fatalf("unexpected catalog: %+v", app.catalog)
	}
	if _, err := os.Stat(filepath.Join(app.profiles, "333.yml")); err != nil {
		t.Fatalf("missing restored profile: %v", err)
	}
}
