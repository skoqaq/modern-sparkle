package main

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

const (
	backupManifestFile = "backup.json"
	backupSettingsFile = "settings.yaml"
	backupCatalogFile  = "list.yml"
	backupProfilePref  = "profiles/"
	maxBackupEntries   = 4096
	maxBackupEntrySize = 64 << 20
	maxBackupTotalSize = 128 << 20
)

var allowedBackupApps = map[string]bool{
	"cfw-backup":    true,
	"clashmodern":   true,
	"clashnative":   true,
	"clashelectron": true,
}

type backupManifest struct {
	App      string `json:"app"`
	Source   string `json:"source,omitempty"`
	Format   int    `json:"format"`
	Created  string `json:"created,omitempty"`
	Profiles int    `json:"profiles"`
}

type backupExportOptions struct {
	Passphrase string
	Recipient  string
}

type backupImportOptions struct {
	Passphrase string
	Identity   string
}

func (a *App) exportBackup() (string, error) {
	return a.exportBackupWithOptions(backupExportOptions{})
}

func (a *App) exportBackupWithOptions(opts backupExportOptions) (string, error) {
	if opts.Passphrase != "" && opts.Recipient != "" {
		return "", errors.New("specify either backup passphrase or age recipient, not both")
	}
	dir := filepath.Join(a.root, "backups")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	manifestBytes, err := json.Marshal(backupManifest{
		App:      "cfw-backup",
		Source:   "clashnative",
		Format:   1,
		Created:  time.Now().Format(time.RFC3339),
		Profiles: len(a.catalog.Files),
	})
	if err != nil {
		return "", err
	}
	if err := writeZipBytes(zw, backupManifestFile, manifestBytes); err != nil {
		return "", err
	}
	settingsBytes, err := yaml.Marshal(a.settings)
	if err != nil {
		return "", err
	}
	if err := writeZipBytes(zw, backupSettingsFile, settingsBytes); err != nil {
		return "", err
	}
	catalogBytes, err := yaml.Marshal(a.catalog)
	if err != nil {
		return "", err
	}
	if err := writeZipBytes(zw, backupCatalogFile, catalogBytes); err != nil {
		return "", err
	}
	for _, p := range a.catalog.Files {
		src := filepath.Join(a.profiles, p.Time)
		data, err := os.ReadFile(src)
		if err != nil {
			if os.IsNotExist(err) {
				continue
			}
			return "", err
		}
		if err := writeZipBytes(zw, backupProfilePref+p.Time, data); err != nil {
			return "", err
		}
	}
	if err := zw.Close(); err != nil {
		return "", err
	}

	payload := buf.Bytes()
	ext := ".zip"
	switch {
	case opts.Recipient != "":
		payload, err = encryptAgeRecipient(payload, opts.Recipient)
		if err != nil {
			return "", err
		}
		ext = ".zip.age"
	case opts.Passphrase != "":
		payload, err = encryptAgePassphrase(payload, opts.Passphrase)
		if err != nil {
			return "", err
		}
		ext = ".zip.age"
	}

	stamp := time.Now().Format("20060102-150405")
	outPath := filepath.Join(dir, fmt.Sprintf("cfw-backup-%s%s", stamp, ext))
	f, err := os.OpenFile(outPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return "", err
	}
	if _, err := f.Write(payload); err != nil {
		_ = f.Close()
		return "", err
	}
	if err := f.Close(); err != nil {
		return "", err
	}
	return outPath, nil
}

func writeZipBytes(zw *zip.Writer, name string, data []byte) error {
	w, err := zw.Create(name)
	if err != nil {
		return err
	}
	_, err = w.Write(data)
	return err
}

func isReservedProfileName(name string) bool {
	lower := strings.ToLower(name)
	return lower == "list.yml" ||
		strings.HasSuffix(lower, ".base") ||
		strings.HasSuffix(lower, ".change") ||
		strings.HasSuffix(lower, ".base.yml") ||
		strings.HasSuffix(lower, ".change.yml")
}

func (a *App) importBackup(archivePath string) error {
	return a.importBackupWithOptions(archivePath, backupImportOptions{})
}

func (a *App) importBackupWithOptions(archivePath string, opts backupImportOptions) error {
	if archivePath == "" {
		return errors.New("missing backup path")
	}
	f, err := os.Open(archivePath)
	if err != nil {
		return err
	}
	head := make([]byte, len(ageHeader))
	n, _ := io.ReadFull(f, head)
	_ = f.Close()

	if isAgeEncrypted(head[:n]) {
		if opts.Passphrase != "" && opts.Identity != "" {
			return errors.New("specify either backup passphrase or age identity, not both")
		}
		raw, err := os.ReadFile(archivePath)
		if err != nil {
			return err
		}
		var plain []byte
		switch {
		case opts.Identity != "":
			plain, err = decryptAgeIdentity(raw, opts.Identity)
		case opts.Passphrase != "":
			plain, err = decryptAgePassphrase(raw, opts.Passphrase)
		default:
			return errors.New("backup is age-encrypted; passphrase or identity required")
		}
		if err != nil {
			return err
		}
		zr, err := zip.NewReader(bytes.NewReader(plain), int64(len(plain)))
		if err != nil {
			return err
		}
		return a.importBackupZip(zr)
	}

	r, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}
	defer r.Close()
	return a.importBackupZip(&r.Reader)
}

func (a *App) importBackupZip(r *zip.Reader) error {
	if len(r.File) > maxBackupEntries {
		return fmt.Errorf("backup exceeds maximum entry count (%d)", maxBackupEntries)
	}

	var manifestRaw []byte
	var settingsRaw []byte
	var catalogRaw []byte
	var declaredTotal int64
	var totalSize int64
	profiles := map[string][]byte{}

	for _, entry := range r.File {
		if entry.Mode()&os.ModeSymlink != 0 {
			return fmt.Errorf("backup contains forbidden symlink entry %q", entry.Name)
		}
		if entry.FileInfo().IsDir() {
			continue
		}
		name := entry.Name
		if strings.HasPrefix(name, "/") || strings.HasPrefix(name, "\\") || strings.Contains(name, "..") {
			continue
		}
		if entry.UncompressedSize64 > maxBackupEntrySize {
			return fmt.Errorf("backup entry %q exceeds size limit", name)
		}
		declaredTotal += int64(entry.UncompressedSize64)
		if declaredTotal > maxBackupTotalSize {
			return errors.New("backup exceeds total uncompressed size limit")
		}
	}

	for _, entry := range r.File {
		if entry.FileInfo().IsDir() {
			continue
		}
		name := entry.Name
		if strings.HasPrefix(name, "/") || strings.HasPrefix(name, "\\") || strings.Contains(name, "..") {
			continue
		}
		rc, err := entry.Open()
		if err != nil {
			return err
		}
		data, err := io.ReadAll(io.LimitReader(rc, maxBackupEntrySize+1))
		rc.Close()
		if err != nil {
			return err
		}
		if int64(len(data)) > maxBackupEntrySize {
			return fmt.Errorf("backup entry %q exceeds size limit", name)
		}
		totalSize += int64(len(data))
		if totalSize > maxBackupTotalSize {
			return errors.New("backup exceeds total uncompressed size limit")
		}
		switch {
		case name == backupManifestFile:
			manifestRaw = data
		case name == backupSettingsFile:
			settingsRaw = data
		case name == backupCatalogFile:
			catalogRaw = data
		case strings.HasPrefix(name, backupProfilePref):
			rest := strings.TrimPrefix(name, backupProfilePref)
			if !validFilename(rest) || isReservedProfileName(rest) {
				return fmt.Errorf("invalid profile entry %q in backup", name)
			}
			profiles[rest] = data
		}
	}

	var manifest backupManifest
	if err := json.Unmarshal(manifestRaw, &manifest); err != nil {
		return errors.New("not a valid CFW backup")
	}
	if manifest.Format != 1 || !allowedBackupApps[manifest.App] {
		return errors.New("not a supported CFW backup")
	}
	if len(settingsRaw) == 0 {
		return errors.New("backup missing settings.yaml")
	}
	if len(catalogRaw) == 0 {
		return errors.New("backup missing list.yml")
	}

	newSettings := map[string]any{}
	if err := yaml.Unmarshal(sanitizeYAMLBytes(settingsRaw), &newSettings); err != nil {
		return fmt.Errorf("invalid settings: %w", err)
	}
	var newCatalog Catalog
	if err := yaml.Unmarshal(sanitizeYAMLBytes(catalogRaw), &newCatalog); err != nil {
		return fmt.Errorf("invalid catalog: %w", err)
	}
	if newCatalog.Files == nil {
		newCatalog.Files = []Profile{}
	}
	seenProfiles := map[string]bool{"list.yml": true}
	for _, p := range newCatalog.Files {
		if !validFilename(p.Time) || isReservedProfileName(p.Time) {
			return fmt.Errorf("invalid profile filename %q in backup catalog", p.Time)
		}
		key := strings.ToLower(p.Time)
		if seenProfiles[key] {
			return fmt.Errorf("duplicate profile filename %q in backup catalog", p.Time)
		}
		seenProfiles[key] = true
	}

	imported := map[string]any{}
	applyDefaults(imported, false)
	for k, v := range newSettings {
		// Backups must never enable arbitrary child process execution.
		if k == "childProcessText" {
			continue
		}
		if valid, err := validatePreference(k, v); err == nil {
			imported[k] = valid
		}
	}
	// Preserve engine-managed keys that are not part of the UI preference schema.
	for _, k := range []string{"coreSecret", "serviceMode", "activeCore", "previousCore", "geoURL", "geoLicense"} {
		if v, ok := a.settings[k]; ok {
			imported[k] = v
		}
	}
	if scalar(imported, "coreSecret") == "" {
		imported["coreSecret"] = newSecret()
	}

	if err := os.MkdirAll(a.profiles, 0o700); err != nil {
		return err
	}

	// Stage changes transactionally so existing profile files are never deleted before
	// new files are durably written, and roll back on any write failure.
	var changes []fileChange
	rollback := func(orig error) error {
		return errors.Join(orig, restoreChanges(changes))
	}
	for name, data := range profiles {
		target := filepath.Join(a.profiles, name)
		prev, err := previousFile(target)
		if err != nil {
			return rollback(err)
		}
		changes = append(changes, fileChange{path: target, before: prev})
		if err := atomicFile(target, data); err != nil {
			return rollback(err)
		}
	}
	catalogPath := filepath.Join(a.profiles, backupCatalogFile)
	prevCatalogFile, err := previousFile(catalogPath)
	if err != nil {
		return rollback(err)
	}
	changes = append(changes, fileChange{path: catalogPath, before: prevCatalogFile})
	if err := atomicFile(catalogPath, sanitizeYAMLBytes(catalogRaw)); err != nil {
		return rollback(err)
	}

	settingsPath := filepath.Join(a.root, "settings.yaml")
	prevSettingsFile, err := previousFile(settingsPath)
	if err != nil {
		return rollback(err)
	}
	changes = append(changes, fileChange{path: settingsPath, before: prevSettingsFile})
	oldSettings := a.settings
	a.settings = imported
	if err := a.persistSettings(); err != nil {
		a.settings = oldSettings
		return rollback(err)
	}

	oldCatalog := a.catalog
	a.catalog = newCatalog
	a.resetCatalogBaseline()
	if err := a.save(); err != nil {
		a.settings = oldSettings
		a.catalog = oldCatalog
		a.resetCatalogBaseline()
		return rollback(err)
	}

	for _, old := range oldCatalog.Files {
		if !seenProfiles[strings.ToLower(old.Time)] {
			if _, ok := profiles[old.Time]; !ok {
				_ = os.Remove(filepath.Join(a.profiles, old.Time))
			}
		}
	}
	if a.engine.bin != "" {
		return a.loadIndex(a.catalog.Index, nil, nil)
	}
	return nil
}
