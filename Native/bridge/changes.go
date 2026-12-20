package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/epiclabs-io/diff3"
)

// CFW stores a subscription's unmodified download and the user's edited copy beside its active YAML.
type fileChange struct {
	path          string
	before, after []byte
}

func companion(path, suffix string) string {
	return strings.TrimSuffix(path, filepath.Ext(path)) + suffix + ".yml"
}

func previousFile(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return nil, nil
	}
	return b, err
}

func restoreChanges(changes []fileChange) error {
	var errs []error
	for i := len(changes) - 1; i >= 0; i-- {
		c := changes[i]
		if c.before == nil {
			if err := os.Remove(c.path); err != nil && !os.IsNotExist(err) {
				errs = append(errs, err)
			}
		} else if err := atomicFile(c.path, c.before); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

func commitChanges(changes []fileChange) error {
	for i, c := range changes {
		if err := atomicFile(c.path, c.after); err != nil {
			return errors.Join(err, restoreChanges(changes[:i]))
		}
	}
	return nil
}

// Move the exact files aside before committing the catalog. This also works
// for linked catalogs, where a rename to the application home could cross volumes.
func (a *App) deleteFiles(paths []string, commit func() error) error {
	dir, err := os.MkdirTemp(a.profiles, ".delete-")
	if err != nil {
		return err
	}
	defer os.Remove(dir)
	var moved []string
	restore := func(err error) error {
		for _, path := range moved {
			err = errors.Join(err, os.Rename(filepath.Join(dir, filepath.Base(path)), path))
		}
		return err
	}
	for _, path := range paths {
		info, err := os.Lstat(path)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return restore(err)
		}
		if info.IsDir() {
			return restore(fmt.Errorf("%s is a directory", path))
		}
		if err := os.Rename(path, filepath.Join(dir, filepath.Base(path))); err != nil {
			return restore(err)
		}
		moved = append(moved, path)
	}
	if err := commit(); err != nil {
		return restore(err)
	}
	for _, path := range moved {
		if err := os.Remove(filepath.Join(dir, filepath.Base(path))); err != nil {
			writeLog(a.root, "gui", "delete profile backup: "+err.Error())
		}
	}
	return nil
}

func (a *App) deleteProfile(i int) error {
	old := a.catalog
	path := filepath.Join(a.profiles, old.Files[i].Time)
	files := []string{path, companion(path, ".base"), companion(path, ".change")}
	err := a.deleteFiles(files, func() error {
		a.catalog.Files = append(old.Files[:i:i], old.Files[i+1:]...)
		if old.Index >= i {
			a.catalog.Index--
		}
		if old.Index != i {
			return a.save()
		}
		if a.catalog.Index < 0 && len(a.catalog.Files) > 0 {
			a.catalog.Index = 0
		}
		return a.loadIndex(a.catalog.Index, nil, &old)
	})
	if err != nil {
		a.catalog = old
	} else if old.Index == i && a.settings["connProfile"] == true {
		a.disconnectAll()
	}
	return err
}

func subscriptionChanges(method, path string, active, incoming []byte) ([]byte, []fileChange, error) {
	basePath, editPath := companion(path, ".base"), companion(path, ".change")
	base, err := previousFile(basePath)
	if err != nil {
		return nil, nil, err
	}
	edit, err := previousFile(editPath)
	if err != nil {
		return nil, nil, err
	}
	if method == "edit" {
		updatedBase := base
		if updatedBase == nil {
			updatedBase = active
		}
		return incoming, []fileChange{{basePath, base, updatedBase}, {editPath, edit, incoming}}, nil
	}
	if edit == nil {
		return incoming, nil, nil
	}
	if base == nil {
		return nil, nil, fmt.Errorf("missing base for %s", filepath.Base(editPath))
	}
	if bytes.Contains(edit, []byte("<<<<<<<")) {
		return nil, nil, errors.New("resolve the conflict in Edit before refreshing")
	}
	result, err := diff3.Merge(bytes.NewReader(edit), bytes.NewReader(base), bytes.NewReader(incoming), false, "local", "subscription")
	if err != nil {
		return nil, nil, err
	}
	merged, err := io.ReadAll(result.Result)
	if err != nil {
		return nil, nil, err
	}
	changes := []fileChange{{basePath, base, incoming}, {editPath, edit, merged}}
	if result.Conflicts {
		if err := commitChanges(changes); err != nil {
			return nil, nil, err
		}
		return nil, nil, errors.New("subscription conflicts with local edits. Open Edit to resolve the marked lines")
	}
	return merged, changes, nil
}
