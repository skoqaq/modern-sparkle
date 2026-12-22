package main

import (
	"os"
	"path/filepath"
	"testing"
)

func writeTestCatalog(t *testing.T, dir string, c Catalog) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := saveYAML(filepath.Join(dir, "list.yml"), c); err != nil {
		t.Fatal(err)
	}
}

func TestThreeWayMergeCatalogKeepsBothProductsEdits(t *testing.T) {
	base := Catalog{
		Files: []Profile{
			{Time: "1.yml", Name: "a"},
			{Time: "2.yml", Name: "b"},
		},
		Index: 0,
		More:  map[string]any{"custom": "keep"},
	}
	disk := base
	disk.Files = []Profile{{Time: "1.yml", Name: "a"}, {Time: "2.yml", Name: "b-other"}}
	disk.Index = 1
	ours := Catalog{
		Files: []Profile{{Time: "1.yml", Name: "a-mine"}, {Time: "2.yml", Name: "b"}},
		Index: 0,
		More:  base.More,
	}
	merged := threeWayMergeCatalog(base, disk, ours)
	if len(merged.Files) != 2 || merged.Files[0].Name != "a-mine" || merged.Files[1].Name != "b-other" {
		t.Fatalf("merged files = %+v", merged.Files)
	}
	if merged.Index != 1 {
		t.Fatalf("selection should follow disk, got %d", merged.Index)
	}
	if merged.More["custom"] != "keep" {
		t.Fatalf("unknown keys lost: %+v", merged.More)
	}
	// Disk-only addition is appended; ours-only addition is kept.
	disk2 := base
	disk2.Files = append(append([]Profile{}, base.Files...), Profile{Time: "3.yml", Name: "new-other"})
	ours2 := base
	ours2.Files = append(append([]Profile{}, base.Files...), Profile{Time: "4.yml", Name: "new-mine"})
	merged2 := threeWayMergeCatalog(base, disk2, ours2)
	got := []string{}
	for _, p := range merged2.Files {
		got = append(got, p.Name)
	}
	want := []string{"a", "b", "new-mine", "new-other"}
	for i := range want {
		if i >= len(got) || got[i] != want[i] {
			t.Fatalf("merged order = %v, want %v", got, want)
		}
	}
	// Our explicit selection wins over disk's.
	ours3 := Catalog{Files: base.Files, Index: 1, More: base.More}
	disk3 := Catalog{Files: []Profile{{Time: "1.yml", Name: "a-other"}, {Time: "2.yml", Name: "b"}}, Index: 0, More: base.More}
	if threeWayMergeCatalog(base, disk3, ours3).Index != 1 {
		t.Fatal("our selection change must win")
	}
	// Disk deletion drops an entry we did not touch.
	disk4 := Catalog{Files: []Profile{{Time: "1.yml", Name: "a"}}, Index: 0, More: base.More}
	merged4 := threeWayMergeCatalog(base, disk4, base)
	if len(merged4.Files) != 1 || merged4.Files[0].Name != "a" {
		t.Fatalf("deletion not honoured: %+v", merged4.Files)
	}
}

func TestMergeMissingProfilesAndLink(t *testing.T) {
	root := t.TempDir()
	local := filepath.Join(root, "local")
	target := filepath.Join(root, "target")
	writeTestCatalog(t, local, Catalog{
		Files: []Profile{{Time: "1.yml", Name: "shared-local"}, {Time: "2.yml", Name: "only-local"}},
		Index: 0,
	})
	writeTestCatalog(t, target, Catalog{
		Files: []Profile{{Time: "1.yml", Name: "shared"}},
		Index: 0,
	})
	mustWrite := func(path, body string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	mustWrite(filepath.Join(local, "1.yml"), "local-1")
	mustWrite(filepath.Join(local, "2.yml"), "local-2")
	mustWrite(filepath.Join(local, "2.base.yml"), "base-2")
	mustWrite(filepath.Join(target, "1.yml"), "target-1")
	merged, err := mergeMissingProfiles(local, target)
	if err != nil || merged != 1 {
		t.Fatalf("mergeMissingProfiles = %d, %v", merged, err)
	}
	cat, err := readCatalog(target)
	if err != nil {
		t.Fatal(err)
	}
	if len(cat.Files) != 2 || cat.Files[0].Name != "shared" || cat.Files[1].Name != "only-local" {
		t.Fatalf("target catalog = %+v", cat.Files)
	}
	if b, _ := os.ReadFile(filepath.Join(target, "1.yml")); string(b) != "target-1" {
		t.Fatal("existing target profile was overwritten")
	}
	if b, _ := os.ReadFile(filepath.Join(target, "2.yml")); string(b) != "local-2" {
		t.Fatal("missing profile not copied")
	}
	if b, _ := os.ReadFile(filepath.Join(target, "2.base.yml")); string(b) != "base-2" {
		t.Fatal("companion file not copied")
	}
	// linkLegacyProfiles replaces an empty leftover directory with a link.
	dest := filepath.Join(root, "home", "profiles")
	if err := os.MkdirAll(dest, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := linkLegacyProfiles(dest, target); err != nil {
		t.Fatalf("linkLegacyProfiles: %v", err)
	}
	if !isDirLink(dest) {
		t.Fatal("dest is not a link")
	}
	if b, err := os.ReadFile(filepath.Join(dest, "1.yml")); err != nil || string(b) != "target-1" {
		t.Fatalf("link does not resolve to target: %q %v", b, err)
	}
	// Rebasing: a concurrent product edit to the shared list.yml since our base
	// snapshot is merged instead of clobbered.
	base := Catalog{Files: []Profile{{Time: "1.yml", Name: "shared"}}, Index: 0}
	ours := Catalog{Files: []Profile{{Time: "1.yml", Name: "shared"}, {Time: "9.yml", Name: "added-by-merge"}}, Index: 0}
	concurrent := Catalog{Files: []Profile{{Time: "1.yml", Name: "renamed-by-other-product"}}, Index: 0}
	writeTestCatalog(t, target, concurrent)
	if err := writeMergedCatalog(target, base, ours); err != nil {
		t.Fatalf("writeMergedCatalog: %v", err)
	}
	cat, err = readCatalog(target)
	if err != nil {
		t.Fatal(err)
	}
	if len(cat.Files) != 2 || cat.Files[0].Name != "renamed-by-other-product" || cat.Files[1].Name != "added-by-merge" {
		t.Fatalf("rebase lost a side: %+v", cat.Files)
	}
}

func TestIsDirLinkIgnoresAncestorLinks(t *testing.T) {
	root := t.TempDir()
	real := filepath.Join(root, "real")
	if err := os.MkdirAll(filepath.Join(real, "profiles"), 0o700); err != nil {
		t.Fatal(err)
	}
	linked := filepath.Join(root, "linked")
	if err := linkDir(real, linked); err != nil {
		t.Skipf("cannot create a directory link here: %v", err)
	}
	if !isDirLink(linked) {
		t.Fatal("the link itself must be reported as a link")
	}
	if isDirLink(filepath.Join(linked, "profiles")) {
		t.Fatal("a plain directory under a linked ancestor must not be reported as a link")
	}
	if isDirLink(filepath.Join(real, "profiles")) {
		t.Fatal("a plain directory must not be reported as a link")
	}
}

func TestLegacyProfilesDirPrefersPortableRoot(t *testing.T) {
	root := t.TempDir()
	// Portable CFW data directory: list.yml sits in the root itself.
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := saveYAML(filepath.Join(root, "list.yml"), Catalog{}); err != nil {
		t.Fatal(err)
	}
	dir, err := legacyProfilesDir(root)
	if err != nil || filepath.Clean(dir) != filepath.Clean(root) {
		t.Fatalf("legacyProfilesDir = %q, %v; want the portable root", dir, err)
	}
	// Custom profilePath wins when the root carries no list.yml.
	root2 := t.TempDir()
	custom := filepath.Join(root2, "custom-profiles")
	if err := os.MkdirAll(custom, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := saveYAML(filepath.Join(root2, "cfw-settings.yaml"), map[string]any{"profilePath": "custom-profiles"}); err != nil {
		t.Fatal(err)
	}
	dir, err = legacyProfilesDir(root2)
	if err != nil || filepath.Clean(dir) != filepath.Clean(custom) {
		t.Fatalf("legacyProfilesDir = %q, %v; want %q", dir, err, custom)
	}
}
