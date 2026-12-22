package main

import (
	"errors"
	"fmt"
	"hash/fnv"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

// Shared subscription catalog helpers: default link to the CFW 0.20.21
// profiles directory (`~/.config/clash/profiles`), merge-and-link for existing
// independent copies, and optimistic rebase when several products write to the
// same linked list.yml.

func idKey(t string) string {
	return strings.ToLower(strings.TrimRight(t, ". "))
}

// isDirLink reports whether the final component of path is a symlink or an
// NTFS junction. Links among the ancestors do not count: a plain directory
// that happens to live under a linked parent is still an independent copy.
func isDirLink(path string) bool {
	if info, err := os.Lstat(path); err == nil && info.Mode()&os.ModeSymlink != 0 {
		return true
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return false
	}
	abs, err := filepath.Abs(path)
	if err != nil {
		return false
	}
	resolvedParent, err := filepath.EvalSymlinks(filepath.Dir(abs))
	if err != nil {
		return false
	}
	want := filepath.Join(resolvedParent, filepath.Base(abs))
	if runtime.GOOS == "windows" {
		return !strings.EqualFold(filepath.Clean(resolved), filepath.Clean(want))
	}
	return filepath.Clean(resolved) != filepath.Clean(want)
}

// linkDir creates a directory link at link pointing to target: a symlink on
// Unix and on Windows with Developer Mode, or an NTFS junction otherwise.
func linkDir(target, link string) error {
	symErr := os.Symlink(target, link)
	if symErr == nil {
		return nil
	}
	if runtime.GOOS != "windows" {
		return symErr
	}
	if _, statErr := os.Lstat(link); statErr == nil {
		return symErr
	}
	// Junctions also work when Windows developer mode is disabled.
	var msg []byte
	created := false
	var lastErr error
	if shell := windowsShell(); shell != "" {
		sh := exec.Command(shell, "-NoProfile", "-NonInteractive", "-Command", "$ErrorActionPreference='Stop'; New-Item -ItemType Junction -Path $env:CFW_LINK -Target $env:CFW_TARGET | Out-Null")
		quiet(sh)
		sh.Env = append(os.Environ(), "CFW_LINK="+link, "CFW_TARGET="+target)
		msg, lastErr = sh.CombinedOutput()
		created = lastErr == nil
	}
	if !created {
		cmdExe := filepath.Join(os.Getenv("SystemRoot"), "System32", "cmd.exe")
		if _, statErr := os.Stat(cmdExe); statErr != nil {
			cmdExe = "cmd.exe"
		}
		sh := exec.Command(cmdExe, "/c", "mklink", "/J", link, target)
		quiet(sh)
		msg, lastErr = sh.CombinedOutput()
		if lastErr != nil {
			return fmt.Errorf("link profiles: %w %s", lastErr, msg)
		}
	}
	return nil
}

// linkLegacyProfiles links dest to the legacy profiles directory when dest is
// absent or an empty leftover from an interrupted first launch.
func linkLegacyProfiles(dest, target string) error {
	target, err := filepath.Abs(target)
	if err != nil {
		return err
	}
	if resolved, e := filepath.EvalSymlinks(target); e == nil {
		target = resolved
	}
	if _, err := os.Lstat(dest); err == nil {
		entries, e := os.ReadDir(dest)
		if e != nil || len(entries) > 0 {
			return errors.New("destination already exists")
		}
		if err = os.Remove(dest); err != nil {
			return err
		}
	}
	return linkDir(target, dest)
}

func restoreProfilesLink(link, backup string) {
	_ = os.Remove(link)
	_ = os.Rename(backup, link)
}

func catalogDigest(b []byte) uint64 {
	h := fnv.New64a()
	_, _ = h.Write(b)
	return h.Sum64()
}

func cloneCatalog(c Catalog) Catalog {
	b, err := yaml.Marshal(c)
	if err != nil {
		return c
	}
	var out Catalog
	if err := yaml.Unmarshal(b, &out); err != nil {
		return c
	}
	if out.Files == nil {
		out.Files = []Profile{}
	}
	return out
}

// writeMergedCatalog writes ours to targetDir/list.yml, rebasing onto
// concurrent edits that landed since base was read — the same optimistic
// policy App.save applies to the shared linked catalog.
func writeMergedCatalog(targetDir string, base, ours Catalog) error {
	listPath := filepath.Join(targetDir, "list.yml")
	merged := ours
	if diskBytes, err := os.ReadFile(listPath); err == nil {
		if baseBytes, e := yaml.Marshal(base); e == nil && catalogDigest(diskBytes) != catalogDigest(baseBytes) {
			disk, err := readCatalog(targetDir)
			if err != nil {
				return fmt.Errorf("catalog changed on disk: %w", err)
			}
			merged = threeWayMergeCatalog(base, disk, ours)
		}
	}
	b, err := yaml.Marshal(merged)
	if err != nil {
		return err
	}
	return atomicFile(listPath, b)
}

// mergeMissingProfiles copies profiles that exist only in localDir into
// targetDir (main file plus .base/.change companions) and appends them to the
// target catalog, keeping its order, index and unknown keys untouched.
func mergeMissingProfiles(localDir, targetDir string) (int, error) {
	local, err := readCatalog(localDir)
	if err != nil {
		return 0, err
	}
	target, err := readCatalog(targetDir)
	if err != nil {
		return 0, err
	}
	base := cloneCatalog(target)
	existing := map[string]bool{}
	for _, p := range target.Files {
		existing[idKey(p.Time)] = true
	}
	merged := 0
	for _, p := range local.Files {
		if existing[idKey(p.Time)] {
			continue
		}
		if _, e := os.Stat(filepath.Join(localDir, p.Time)); e != nil {
			continue
		}
		stem := strings.TrimSuffix(p.Time, filepath.Ext(p.Time))
		for i, n := range []string{p.Time, stem + ".base.yml", stem + ".change.yml"} {
			b, e := os.ReadFile(filepath.Join(localDir, n))
			if os.IsNotExist(e) && i > 0 {
				continue
			}
			if e != nil {
				return merged, e
			}
			out := filepath.Join(targetDir, n)
			if e = atomicFile(out, b); e != nil {
				return merged, e
			}
			if info, se := os.Stat(filepath.Join(localDir, n)); se == nil {
				_ = os.Chtimes(out, info.ModTime(), info.ModTime())
			}
		}
		target.Files = append(target.Files, p)
		merged++
	}
	if merged > 0 {
		if err := writeMergedCatalog(targetDir, base, target); err != nil {
			return merged, err
		}
	}
	return merged, nil
}

// threeWayMergeCatalog rebases concurrent catalog edits: base is the snapshot
// ours derives from and disk is what another product wrote meanwhile. Our
// edits win per entry, disk-only additions are appended, untouched entries
// follow disk, and the selection follows whichever side changed it.
func threeWayMergeCatalog(base, disk, ours Catalog) Catalog {
	baseBy := map[string]Profile{}
	for _, p := range base.Files {
		baseBy[idKey(p.Time)] = p
	}
	diskBy := map[string]Profile{}
	for _, p := range disk.Files {
		diskBy[idKey(p.Time)] = p
	}
	files := []Profile{}
	seen := map[string]bool{}
	for _, o := range ours.Files {
		key := idKey(o.Time)
		if seen[key] {
			continue
		}
		seen[key] = true
		b, inBase := baseBy[key]
		d, inDisk := diskBy[key]
		switch {
		case !inDisk:
			// Deleted on disk: keep it only when we changed or added it.
			if !inBase || !reflect.DeepEqual(o, b) {
				files = append(files, o)
			}
		case inBase && reflect.DeepEqual(o, b):
			// Only the other side changed it: take disk.
			files = append(files, d)
		default:
			files = append(files, o)
		}
	}
	for _, d := range disk.Files {
		key := idKey(d.Time)
		if _, inBase := baseBy[key]; !seen[key] && !inBase {
			seen[key] = true
			files = append(files, d)
		}
	}
	selectedID := func(c Catalog) (string, bool) {
		if c.Index >= 0 && c.Index < len(c.Files) {
			return idKey(c.Files[c.Index].Time), true
		}
		return "", false
	}
	baseSel, _ := selectedID(base)
	oursSel, oursSet := selectedID(ours)
	diskSel, diskSet := selectedID(disk)
	targetSel := ""
	hasTarget := false
	if oursSel != baseSel || (oursSet != (baseSel != "")) {
		targetSel, hasTarget = oursSel, oursSet
	} else if diskSet {
		targetSel, hasTarget = diskSel, true
	}
	index := -1
	if hasTarget {
		for i, p := range files {
			if idKey(p.Time) == targetSel {
				index = i
				break
			}
		}
	}
	more := map[string]any{}
	for k, v := range disk.More {
		more[k] = v
	}
	for k, v := range ours.More {
		if bv, ok := base.More[k]; !ok || !reflect.DeepEqual(bv, v) {
			more[k] = v
		}
	}
	for k := range base.More {
		if _, ok := ours.More[k]; !ok {
			delete(more, k)
		}
	}
	if len(more) == 0 {
		more = nil
	}
	return Catalog{Files: files, Index: index, More: more}
}

// resetCatalogBaseline records the on-disk catalog as the base snapshot.
func (a *App) resetCatalogBaseline() {
	b, _ := os.ReadFile(filepath.Join(a.profiles, "list.yml"))
	a.catalogBase = cloneCatalog(a.catalog)
	a.catalogStamp = catalogDigest(b)
}

// profilesLinkInfo reports whether the catalog is linked, the shared legacy
// target when it exists and differs, and whether the one-time prompt applies.
func (a *App) profilesLinkInfo() (bool, string, bool) {
	linked := isDirLink(a.profiles)
	local := resolvedCatalog(a.profiles)
	legacyTarget := ""
	if dir, err := legacyProfilesDir(a.legacy); err == nil {
		if _, e := os.Stat(filepath.Join(dir, "list.yml")); e == nil {
			abs, e2 := filepath.Abs(resolvedCatalog(dir))
			if e2 == nil {
				same := abs == local
				if runtime.GOOS == "windows" {
					same = strings.EqualFold(abs, local)
				}
				if !same {
					legacyTarget = abs
				}
			}
		}
	}
	dismissed, _ := a.settings["profilesLinkPromptDismissed"].(bool)
	_, listErr := os.Stat(filepath.Join(a.profiles, "list.yml"))
	prompt := !linked && legacyTarget != "" && !dismissed && listErr == nil
	return linked, legacyTarget, prompt
}

func (a *App) dismissProfilesLink() error {
	a.settings["profilesLinkPromptDismissed"] = true
	return a.persistSettings()
}

// linkDefaultProfiles merges local-only subscriptions into the shared legacy
// catalog, backs up the local copy and replaces profiles/ with a link to it.
func (a *App) linkDefaultProfiles() (map[string]any, error) {
	dir, err := legacyProfilesDir(a.legacy)
	if err != nil {
		return nil, err
	}
	target, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	if resolved, e := filepath.EvalSymlinks(target); e == nil {
		target = resolved
	}
	if _, e := os.Stat(filepath.Join(target, "list.yml")); e != nil {
		return nil, errors.New("The shared subscription catalog was not found")
	}
	local := resolvedCatalog(a.profiles)
	same := local == target
	if runtime.GOOS == "windows" {
		same = strings.EqualFold(local, target)
	}
	if same {
		return map[string]any{"merged": 0, "profiles": target}, nil
	}
	if info, e := os.Stat(a.profiles); e != nil || !info.IsDir() || isDirLink(a.profiles) {
		return nil, errors.New("Current profiles directory is not an independent copy")
	}
	merged, err := mergeMissingProfiles(a.profiles, target)
	if err != nil {
		return nil, err
	}
	backup := filepath.Join(a.root, fmt.Sprintf("profiles-backup-%d", time.Now().UnixNano()))
	if err = os.Rename(a.profiles, backup); err != nil {
		return nil, fmt.Errorf("back up the current profiles directory: %w", err)
	}
	if err = linkDir(target, a.profiles); err != nil {
		_ = os.Rename(backup, a.profiles)
		return nil, err
	}
	oldCatalog := a.catalog
	reloaded, err := readCatalog(a.profiles)
	if err != nil {
		restoreProfilesLink(a.profiles, backup)
		return nil, err
	}
	a.catalog = reloaded
	if err = a.apply(a.catalog.Index); err != nil {
		restoreProfilesLink(a.profiles, backup)
		a.catalog = oldCatalog
		_ = a.apply(a.catalog.Index)
		return nil, err
	}
	a.resetCatalogBaseline()
	return map[string]any{"merged": merged, "profiles": target}, nil
}
