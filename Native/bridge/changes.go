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
