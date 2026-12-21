package main

import (
	"archive/zip"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"
)

type Asset struct {
	Name   string `json:"name"`
	URL    string `json:"browser_download_url"`
	Digest string `json:"digest"`
}
type Release struct {
	Tag    string  `json:"tag_name"`
	Assets []Asset `json:"assets"`
}

func officialAsset() (string, Asset, error) {
	client := http.Client{Timeout: 15 * time.Second}
	r, e := client.Get("https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")
	if e != nil {
		return "", Asset{}, e
	}
	defer r.Body.Close()
	if r.StatusCode != 200 {
		return "", Asset{}, fmt.Errorf("GitHub: %s", r.Status)
	}
	var release Release
	if e = json.NewDecoder(io.LimitReader(r.Body, 4<<20)).Decode(&release); e != nil {
		return "", Asset{}, e
	}
	if !regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(release.Tag) {
		return "", Asset{}, errors.New("invalid release tag")
	}
	ext := ".gz"
	if runtime.GOOS == "windows" {
		ext = ".zip"
	}
	name := "mihomo-" + runtime.GOOS + "-amd64-v1-" + release.Tag + ext
	for _, a := range release.Assets {
		if a.Name == name && strings.HasPrefix(a.URL, "https://github.com/MetaCubeX/mihomo/releases/download/") && regexp.MustCompile(`^sha256:[a-f0-9]{64}$`).MatchString(a.Digest) {
			return release.Tag, a, nil
		}
	}
	return "", Asset{}, errors.New("no verified x64 core available")
}
func unpackCore(asset Asset) ([]byte, error) {
	client := http.Client{Timeout: 3 * time.Minute}
	res, e := client.Get(asset.URL)
	if e != nil {
		return nil, e
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return nil, fmt.Errorf("download: %s", res.Status)
	}
	const limit = 192 << 20
	b, e := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if e != nil {
		return nil, e
	}
	sum := sha256.Sum256(b)
	if len(b) > limit || asset.Digest != "sha256:"+hex.EncodeToString(sum[:]) {
		return nil, errors.New("core archive verification failed")
	}
	var reader io.ReadCloser
	if strings.HasSuffix(asset.Name, ".zip") {
		z, e := zip.NewReader(bytes.NewReader(b), int64(len(b)))
		if e != nil {
			return nil, e
		}
		for _, f := range z.File {
			if strings.HasSuffix(f.Name, ".exe") {
				if reader != nil {
					return nil, errors.New("multiple executables in archive")
				}
				reader, e = f.Open()
				if e != nil {
					return nil, e
				}
			}
		}
	} else {
		reader, e = gzip.NewReader(bytes.NewReader(b))
		if e != nil {
			return nil, e
		}
	}
	if reader == nil {
		return nil, errors.New("empty core archive")
	}
	defer reader.Close()
	out, e := io.ReadAll(io.LimitReader(reader, limit+1))
	if len(out) > limit {
		return nil, errors.New("core too large")
	}
	return out, e
}
func (a *App) corePath(tag string) string {
	if tag == "" || tag == "bundled" {
		return a.bundled
	}
	name := "mihomo"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	return filepath.Join(a.root, "cores", tag, name)
}
func (a *App) activate(tag string) error {
	if tag != "bundled" && !regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(tag) {
		return errors.New("invalid core version")
	}
	if a.engine.managed && runtime.GOOS == "windows" && tag != "bundled" {
		return errors.New("Turn off Windows service mode before switching the core")
	}
	old := a.engine.bin
	previous, _ := a.settings["activeCore"].(string)
	if previous == "" {
		previous = "bundled"
	}
	if previous == tag {
		return nil
	}
	next := a.corePath(tag)
	if info, err := os.Stat(next); err != nil {
		return err
	} else if !info.Mode().IsRegular() {
		return errors.New("invalid core file")
	}
	if err := a.engine.stop(); err != nil {
		return err
	}
	a.engine.bin = next
	if err := a.apply(a.catalog.Index); err != nil {
		a.engine.bin = old
		if e := a.apply(a.catalog.Index); e != nil {
			return fmt.Errorf("%v; restoring previous core: %w", err, e)
		}
		return err
	}
	oldRollback := a.settings["previousCore"]
	a.settings["activeCore"] = tag
	a.settings["previousCore"] = previous
	if e := saveYAML(filepath.Join(a.root, "settings.yaml"), a.settings); e != nil {
		if stopErr := a.engine.stop(); stopErr != nil {
			return errors.Join(e, stopErr)
		}
		a.engine.bin = old
		a.settings["activeCore"] = previous
		a.settings["previousCore"] = oldRollback
		return errors.Join(e, a.apply(a.catalog.Index))
	}
	return nil
}
func (a *App) updateCore() (any, error) {
	tag, asset, e := officialAsset()
	if e != nil {
		return nil, e
	}
	b, e := unpackCore(asset)
	if e != nil {
		return nil, e
	}
	dest := a.corePath(tag)
	if a.engine.bin == dest {
		return tag, nil
	}
	if e = os.MkdirAll(filepath.Dir(dest), 0700); e != nil {
		return nil, e
	}
	if e = atomicFile(dest, b); e != nil {
		return nil, e
	}
	if e = os.Chmod(dest, 0700); e != nil {
		return nil, e
	}
	return tag, a.activate(tag)
}
func (a *App) system(action, arg string) (string, error) {
	cmd := exec.Command(a.helper, action, arg)
	quiet(cmd)
	cmd.Env = append(os.Environ(), "CFW_NATIVE_HOME="+a.root)
	out, e := cmd.CombinedOutput()
	if e != nil {
		return "", fmt.Errorf("%s: %s", e, out)
	}
	return strings.TrimSpace(string(out)), nil
}
func (a *App) importFolder(source string, link bool) error {
	holder, e := os.MkdirTemp(a.root, "profiles-import-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(holder)
	candidate := filepath.Join(holder, "profiles")
	var c Catalog
	if link {
		dir := source
		if _, err := os.Stat(filepath.Join(dir, "list.yml")); os.IsNotExist(err) {
			dir, e = resolveLegacy(source)
			if e != nil {
				return e
			}
		}
		dir, e = filepath.EvalSymlinks(dir)
		if e != nil {
			return e
		}
		dir, e = filepath.Abs(dir)
		if e != nil {
			return e
		}
		local, e := filepath.EvalSymlinks(a.profiles)
		if e != nil {
			return e
		}
		if same, err := filepath.Rel(local, dir); err == nil && (same == "." || (same != ".." && !strings.HasPrefix(same, ".."+string(os.PathSeparator)))) {
			return errors.New("Select a profiles directory outside the current catalog")
		}
		c, e = readCatalog(dir)
		if e == nil {
			e = os.Symlink(dir, candidate)
		}
		if e != nil && runtime.GOOS == "windows" {
			if _, statErr := os.Stat(candidate); !os.IsNotExist(statErr) {
				return e
			}
			// Junctions also work when Windows developer mode is disabled.
			if c, e = readCatalog(dir); e != nil {
				return e
			}
			var msg []byte
			created := false
			if shell := windowsShell(); shell != "" {
				sh := exec.Command(shell, "-NoProfile", "-NonInteractive", "-Command", "$ErrorActionPreference='Stop'; New-Item -ItemType Junction -Path $env:CFW_LINK -Target $env:CFW_TARGET | Out-Null")
				quiet(sh)
				sh.Env = append(os.Environ(), "CFW_LINK="+candidate, "CFW_TARGET="+dir)
				msg, e = sh.CombinedOutput()
				created = e == nil
			}
			if !created {
				cmdExe := filepath.Join(os.Getenv("SystemRoot"), "System32", "cmd.exe")
				if _, statErr := os.Stat(cmdExe); statErr != nil {
					cmdExe = "cmd.exe"
				}
				sh := exec.Command(cmdExe, "/c", "mklink", "/J", candidate, dir)
				quiet(sh)
				msg, e = sh.CombinedOutput()
			}
			if e != nil {
				return fmt.Errorf("link profiles: %w %s", e, msg)
			}
		}
	} else {
		c, e = importLegacy(source, candidate)
	}
	if e != nil {
		return e
	}
	// Apply before committing the folder, retaining the previous catalog on error.
	old, oldDir := a.catalog, a.profiles
	a.catalog = c
	a.profiles = candidate
	if e = a.apply(c.Index); e != nil {
		a.catalog = old
		a.profiles = oldDir
		a.apply(old.Index)
		return e
	}
	backup := filepath.Join(a.root, fmt.Sprintf("profiles-backup-%d", time.Now().UnixNano()))
	a.profiles = oldDir
	if e = os.Rename(oldDir, backup); e == nil {
		e = os.Rename(candidate, oldDir)
		if e != nil {
			os.Rename(backup, oldDir)
		}
	}
	if e != nil {
		a.catalog = old
		a.apply(old.Index)
	}
	return e
}
