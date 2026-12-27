package main

import (
	"archive/zip"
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

func (a *App) exportBackup() (string, error) {
	dir := filepath.Join(a.root, "backups")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	stamp := time.Now().Format("20060102-150405")
	outPath := filepath.Join(dir, fmt.Sprintf("cfw-backup-%s.zip", stamp))
	f, err := os.Create(outPath)
	if err != nil {
		return "", err
	}
	defer f.Close()

	zw := zip.NewWriter(f)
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

func (a *App) importBackup(archivePath string) error {
	if archivePath == "" {
		return errors.New("missing backup path")
	}
	r, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}
	defer r.Close()

	var manifestRaw []byte
	var settingsRaw []byte
	var catalogRaw []byte
	profiles := map[string][]byte{}

	for _, entry := range r.File {
		name := entry.Name
		if strings.HasPrefix(name, "/") || strings.HasPrefix(name, "\\") || strings.Contains(name, "..") {
			continue
		}
		rc, err := entry.Open()
		if err != nil {
			return err
		}
		data, err := io.ReadAll(rc)
		rc.Close()
		if err != nil {
			return err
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
			if rest != "" && !strings.Contains(rest, "/") && !strings.Contains(rest, "\\") {
				profiles[rest] = data
			}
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

	imported := map[string]any{}
	for k, v := range newSettings {
		if valid, err := validatePreference(k, v); err == nil {
			imported[k] = valid
		}
	}

	if err := os.MkdirAll(a.profiles, 0o700); err != nil {
		return err
	}
	for _, old := range a.catalog.Files {
		_ = os.Remove(filepath.Join(a.profiles, old.Time))
	}
	for name, data := range profiles {
		if err := atomicFile(filepath.Join(a.profiles, name), data); err != nil {
			return err
		}
	}
	if err := atomicFile(filepath.Join(a.profiles, backupCatalogFile), sanitizeYAMLBytes(catalogRaw)); err != nil {
		return err
	}

	a.settings = imported
	if err := a.persistSettings(); err != nil {
		return err
	}
	a.catalog = newCatalog
	a.resetCatalogBaseline()
	if err := a.save(); err != nil {
		return err
	}
	if a.engine.bin != "" {
		return a.loadIndex(a.catalog.Index, nil, nil)
	}
	return nil
}
