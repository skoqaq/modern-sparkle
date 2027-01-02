package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"maps"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/net/idna"

	"go.yaml.in/yaml/v3"
)

func normalizeSubscriptionURL(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return raw, err
	}
	ascii, err := idna.Lookup.ToASCII(u.Hostname())
	if err != nil || ascii == u.Hostname() {
		return raw, nil
	}
	if port := u.Port(); port != "" {
		u.Host = net.JoinHostPort(ascii, port)
	} else {
		u.Host = ascii
	}
	return u.String(), nil
}

// CFW uses time as the YAML filename, independently of its human-readable name.
// Unknown entries must survive reordering, edits and a refresh.
type Profile struct {
	Time     string           `yaml:"time" json:"time"`
	Name     string           `yaml:"name" json:"name"`
	URL      string           `yaml:"url" json:"url"`
	Interval int              `yaml:"interval,omitempty" json:"interval"`
	Sub      map[string]int64 `yaml:"subInfo,omitempty" json:"subInfo"`
	More     map[string]any   `yaml:",inline" json:"-"`
}
type Catalog struct {
	Files []Profile      `yaml:"files" json:"files"`
	Index int            `yaml:"index" json:"index"`
	More  map[string]any `yaml:",inline" json:"-"`
}

func resolvedCatalog(dir string) string {
	if actual, e := filepath.EvalSymlinks(dir); e == nil {
		return actual
	}
	return dir
}
func readCatalog(dir string) (Catalog, error) {
	c := Catalog{Index: -1, Files: []Profile{}}
	b, err := os.ReadFile(filepath.Join(dir, "list.yml"))
	if err != nil {
		return c, err
	}
	if err = yaml.Unmarshal(sanitizeYAMLBytes(b), &c); err != nil {
		return c, err
	}
	seen := map[string]bool{"list.yml": true}
	for _, p := range c.Files {
		for _, name := range []string{p.Time, companion(p.Time, ".base"), companion(p.Time, ".change")} {
			if runtime.GOOS == "windows" {
				name = strings.ToLower(strings.TrimRight(name, ". "))
			}
			if !validFilename(name) || seen[name] {
				return c, fmt.Errorf("invalid or duplicate profile filename %q", p.Time)
			}
			seen[name] = true
		}
	}
	if c.Index < -1 || c.Index >= len(c.Files) {
		// Legacy lists can drift out of range (manually deleted profiles):
		// treat as "no selection" instead of rejecting the whole catalog.
		c.Index = -1
	}
	if c.Files == nil {
		c.Files = []Profile{}
	}
	return c, nil
}
func validFilename(s string) bool {
	return s != "" && s != "." && s != ".." && !strings.ContainsAny(s, "/\\:\x00") && filepath.Base(s) == s
}

func sameOrigin(a, b *url.URL) bool {
	if a == nil || b == nil {
		return false
	}
	return strings.EqualFold(a.Scheme, b.Scheme) && strings.EqualFold(a.Host, b.Host)
}

func safeRedirectHeader(name string) bool {
	switch strings.ToLower(name) {
	case "user-agent", "accept", "accept-language", "accept-encoding", "cache-control", "pragma", "range":
		return true
	}
	return false
}
func atomicFile(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".cfw-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), path)
}
func saveYAML(path string, value any) error {
	b, err := yaml.Marshal(value)
	if err != nil {
		return err
	}
	return atomicFile(path, b)
}
func readMapping(path string) (map[string]any, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return decodeMapping(b)
}
func sanitizeYAMLBytes(b []byte) []byte {
	b = bytes.TrimPrefix(b, []byte{0xEF, 0xBB, 0xBF})
	if !utf8.Valid(b) {
		b = bytes.ToValidUTF8(b, []byte("\ufffd"))
	}
	// Drop C0/C1 control characters except tab/CR/LF. Upstream CFW tolerates
	// subscription metadata that carries them (they show up in real-world
	// list.yml files); yaml.v3 rejects the whole document instead.
	return []byte(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\t' && r != '\n' && r != '\r' {
			return -1
		}
		return r
	}, string(b)))
}
func decodeMapping(b []byte) (map[string]any, error) {
	b = sanitizeYAMLBytes(b)
	if len(bytes.TrimSpace(b)) == 0 {
		return nil, errors.New("empty YAML configuration")
	}
	var m map[string]any
	err := yaml.Unmarshal(b, &m)
	if err == nil && m == nil {
		err = errors.New("empty YAML configuration")
	}
	return m, err
}
func findProfile(c Catalog, id string) (int, error) {
	for i, p := range c.Files {
		if p.Time == id {
			return i, nil
		}
	}
	return -1, fmt.Errorf("unknown profile %q", id)
}
func resolveLegacy(root string) (string, error) {
	dir := filepath.Join(root, "profiles")
	settings, err := readMapping(filepath.Join(root, "cfw-settings.yaml"))
	if err != nil {
		if !os.IsNotExist(err) {
			log.Printf("resolveLegacy: ignoring corrupt cfw-settings.yaml (%v); falling back to %s", err, dir)
		}
		return dir, nil
	}
	if p, ok := settings["profilePath"].(string); ok {
		p = strings.TrimSpace(p)
		if p != "" {
			if filepath.IsAbs(p) {
				dir = p
			} else {
				dir = filepath.Join(root, p)
			}
		}
	}
	return dir, nil
}

// legacyProfilesDir resolves the directory that holds the legacy catalog: the
// profilePath from cfw-settings.yaml, or the legacy root itself when it
// carries list.yml directly (portable CFW data directories). Matches the
// resolution order of importLegacy.
func legacyProfilesDir(root string) (string, error) {
	dir, err := resolveLegacy(root)
	if err != nil {
		return "", err
	}
	if _, e := os.Stat(filepath.Join(root, "list.yml")); e == nil {
		dir = root
	}
	return dir, nil
}

// Stage the complete list and its YAML companions before exposing it. The source may
// be a portable CFW data directory or a custom profiles directory from its settings.
func importLegacy(root, dest string) (Catalog, error) {
	dir, err := resolveLegacy(root)
	if err != nil {
		return Catalog{}, err
	}
	if _, err = os.Stat(filepath.Join(root, "list.yml")); err == nil {
		dir = root
	}
	c, err := readCatalog(dir)
	if err != nil {
		return c, err
	}
	// Drop entries whose main file is gone (manually deleted profiles) instead
	// of failing the whole import, matching upstream CFW tolerance.
	kept := c.Files[:0]
	for _, p := range c.Files {
		if _, e := os.Stat(filepath.Join(dir, p.Time)); e == nil {
			kept = append(kept, p)
		}
	}
	if len(kept) != len(c.Files) {
		log.Printf("importLegacy: dropped %d catalog entries with missing files", len(c.Files)-len(kept))
	}
	c.Files = kept
	if c.Index >= len(c.Files) {
		c.Index = -1
	}
	stage, err := os.MkdirTemp(filepath.Dir(dest), ".profiles-import-")
	if err != nil {
		return c, err
	}
	defer os.RemoveAll(stage)
	for _, p := range c.Files {
		stem := strings.TrimSuffix(p.Time, filepath.Ext(p.Time))
		for i, n := range []string{p.Time, stem + ".base.yml", stem + ".change.yml"} {
			b, e := os.ReadFile(filepath.Join(dir, n))
			if os.IsNotExist(e) && i > 0 {
				continue
			}
			if e != nil {
				return c, e
			}
			out := filepath.Join(stage, n)
			if e = os.WriteFile(out, b, 0600); e == nil {
				if info, se := os.Stat(filepath.Join(dir, n)); se == nil {
					e = os.Chtimes(out, info.ModTime(), info.ModTime())
				}
			}
			if e != nil {
				return c, e
			}
		}
	}
	if err = saveYAML(filepath.Join(stage, "list.yml"), c); err != nil {
		return c, err
	}
	// Legacy local providers live at the legacy root (upstream ran mihomo with
	// `-d` there). Byte-copy only: rule-provider files can be binary MRS or
	// zstd blobs that must never be YAML-decoded.
	if providers := filepath.Join(root, "providers"); isDir(providers) {
		if err = copyDir(providers, filepath.Join(stage, "providers")); err != nil {
			return c, err
		}
	}
	if _, err = os.Stat(dest); err == nil {
		entries, e := os.ReadDir(dest)
		// A leftover empty profiles directory from an interrupted first launch
		// must not brick the import; only refuse a non-empty destination.
		if e != nil || len(entries) > 0 {
			return c, errors.New("destination already exists")
		}
		if err = os.Remove(dest); err != nil {
			return c, err
		}
	}
	return c, os.Rename(stage, dest)
}

func isDir(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

func copyDir(src, dst string) error {
	return filepath.WalkDir(src, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, e := filepath.Rel(src, p)
		if e != nil {
			return e
		}
		out := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(out, 0700)
		}
		if !d.Type().IsRegular() {
			return nil
		}
		b, e := os.ReadFile(p)
		if e != nil {
			return e
		}
		if e = os.WriteFile(out, b, 0600); e != nil {
			return e
		}
		if info, se := d.Info(); se == nil {
			return os.Chtimes(out, info.ModTime(), info.ModTime())
		}
		return nil
	})
}
func subinfo(header string) map[string]int64 {
	m := map[string]int64{}
	for _, part := range strings.Split(header, ";") {
		k, v, ok := strings.Cut(strings.TrimSpace(part), "=")
		if !ok {
			continue
		}
		switch k {
		case "upload", "download", "total", "expire":
			if n, e := strconv.ParseInt(strings.TrimSpace(v), 10, 64); e == nil && n >= 0 {
				m[k] = n
			}
		}
	}
	return m
}
func isLoopbackHost(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	if ip := net.ParseIP(host); ip != nil && ip.IsLoopback() {
		return true
	}
	return false
}
func extractDispositionFilename(header string) string {
	if header == "" {
		return ""
	}
	if _, params, err := mime.ParseMediaType(header); err == nil && strings.TrimSpace(params["filename"]) != "" {
		return strings.TrimSpace(params["filename"])
	}
	if m := regexp.MustCompile(`(?i)filename\*=(?:UTF-8''|utf-8'')?([^;\r\n]+)`).FindStringSubmatch(header); len(m) > 1 {
		if decoded, err := url.PathUnescape(strings.Trim(strings.TrimSpace(m[1]), `"'`)); err == nil && decoded != "" {
			return filepath.Base(decoded)
		}
	}
	if m := regexp.MustCompile(`(?i)filename="?([^";\r\n]+)"?`).FindStringSubmatch(header); len(m) > 1 {
		if name := strings.TrimSpace(m[1]); name != "" {
			return filepath.Base(name)
		}
	}
	return ""
}
func applyHeaderLines(req *http.Request, raw string) (forceDirect bool) {
	for _, line := range strings.Split(raw, "\n") {
		key, val, found := strings.Cut(line, ":")
		if !found {
			continue
		}
		k := strings.TrimSpace(key)
		v := strings.TrimSpace(val)
		if k == "" {
			continue
		}
		if strings.EqualFold(k, "X-CFW-Proxy") {
			if strings.EqualFold(v, "direct") {
				forceDirect = true
			}
			continue
		}
		req.Header.Set(k, v)
	}
	return forceDirect
}
func isBlockedSubscriptionHost(host string, redirect bool) bool {
	host = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if host == "" {
		return true
	}
	if host == "localhost" {
		return redirect
	}
	if strings.HasSuffix(host, ".localhost") {
		return true
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	if ip.IsLoopback() {
		return redirect
	}
	return isBlockedScriptIP(ip)
}

func validateSubscriptionURL(address string, redirect bool) error {
	parsed, err := url.Parse(address)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "https" && parsed.Scheme != "http") {
		if redirect {
			return errors.New("subscription redirect must use HTTP or HTTPS")
		}
		return errors.New("enter an HTTP or HTTPS subscription URL")
	}
	if isBlockedSubscriptionHost(parsed.Hostname(), redirect) {
		if redirect {
			return errors.New("subscription redirect target is a blocked private address")
		}
		return errors.New("subscription target is a blocked private address")
	}
	return nil
}

func fetchProfile(p Profile, options ...downloadOptions) (Profile, []byte, error) {
	fetchURL := p.URL
	if normalized, err := normalizeSubscriptionURL(p.URL); err == nil && normalized != "" {
		fetchURL = normalized
	}
	if err := validateSubscriptionURL(fetchURL, false); err != nil {
		return p, nil, err
	}
	u, err := url.Parse(fetchURL)
	if err != nil || u.Host == "" || (u.Scheme != "https" && u.Scheme != "http") {
		return p, nil, errors.New("enter an HTTP or HTTPS subscription URL")
	}
	var opts downloadOptions
	if len(options) > 0 {
		opts = options[0]
	}
	buildRequest := func(direct bool) (*http.Client, *http.Request, bool, error) {
		client := &http.Client{
			Timeout:   40 * time.Second,
			Transport: newSubscriptionTransport(),
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				if len(via) >= 10 {
					return errors.New("stopped after 10 redirects")
				}
				if err := validateSubscriptionURL(req.URL.String(), true); err != nil {
					return err
				}
				if len(via) > 0 && !sameOrigin(via[0].URL, req.URL) {
					// Never forward subscription credentials/custom headers to a
					// different origin after a redirect.
					for name := range req.Header {
						if !safeRedirectHeader(name) {
							req.Header.Del(name)
						}
					}
				}
				return nil
			},
		}
		req, err := http.NewRequest("GET", fetchURL, nil)
		if err != nil {
			return nil, nil, false, err
		}
		req.Header.Set("User-Agent", "clash.meta")
		req.Header.Set("Pragma", "no-cache")
		forceDirect := direct || isLoopbackHost(u.Hostname())
		if err := opts.configure(client, req, p.URL); err != nil {
			return nil, nil, false, err
		}
		if strings.EqualFold(req.Header.Get("X-CFW-Proxy"), "direct") {
			forceDirect = true
			req.Header.Del("X-CFW-Proxy")
		}
		if headers, ok := p.More["headers"].(string); ok {
			if applyHeaderLines(req, headers) {
				forceDirect = true
			}
		}
		if forceDirect {
			if tr, ok := client.Transport.(*http.Transport); ok && tr != nil {
				cloned := tr.Clone()
				cloned.Proxy = nil
				client.Transport = cloned
			} else if st, ok := client.Transport.(subscriptionTransport); ok {
				if st.insecure != nil {
					st.insecure.Proxy = nil
				}
				tr := newSubscriptionTransport()
				tr.Proxy = nil
				st.fallback = tr
				client.Transport = st
			} else {
				tr := newSubscriptionTransport()
				tr.Proxy = nil
				client.Transport = tr
			}
		}
		return client, req, forceDirect, nil
	}
	doOnce := func(direct bool) (http.Header, []byte, bool, error) {
		client, req, usedDirect, err := buildRequest(direct)
		if err != nil {
			return nil, nil, usedDirect, err
		}
		res, err := client.Do(req)
		if err != nil {
			return nil, nil, usedDirect, err
		}
		defer res.Body.Close()
		if res.StatusCode < 200 || res.StatusCode >= 300 {
			return nil, nil, usedDirect, fmt.Errorf("subscription returned %s", res.Status)
		}
		const limit = 32 << 20
		b, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
		if err != nil {
			return nil, nil, usedDirect, err
		}
		if len(b) > limit {
			return nil, nil, usedDirect, errors.New("subscription exceeds 32 MiB")
		}
		b = sanitizeYAMLBytes(b)
		if len(bytes.TrimSpace(b)) == 0 {
			return nil, nil, usedDirect, errors.New("subscription returned an empty response")
		}
		return res.Header, b, usedDirect, nil
	}
	resHeader, b, usedDirect, err := doOnce(false)
	if err != nil && !usedDirect {
		if h2, b2, _, err2 := doOnce(true); err2 == nil {
			resHeader, b, err = h2, b2, nil
		}
	}
	if err != nil {
		return p, nil, err
	}
	if opts.parsers != "" {
		b, err = opts.parse(p, b)
		if err != nil {
			return p, nil, err
		}
		b = sanitizeYAMLBytes(b)
	}
	if _, err = decodeMapping(b); err != nil {
		return p, nil, err
	}
	if p.Name == "" {
		p.Name = filepath.Base(u.Path)
		if p.Name == "." || p.Name == "/" || p.Name == "" {
			p.Name = u.Host
		}
		if name := extractDispositionFilename(resHeader.Get("Content-Disposition")); name != "" {
			p.Name = name
		}
	}
	p.Sub = subinfo(resHeader.Get("Subscription-Userinfo"))
	if len(p.Sub) == 0 {
		if m := regexp.MustCompile(`(?im)^#\s*subscription-userinfo:\s*(.+)$`).FindSubmatch(b); len(m) > 1 {
			p.Sub = subinfo(string(m[1]))
		}
	}
	if hrs, e := strconv.Atoi(resHeader.Get("Profile-Update-Interval")); e == nil && hrs >= 0 {
		if hrs > 8760 {
			hrs = 8760
		}
		p.Interval = hrs
	}
	if homepage := resHeader.Get("Profile-Web-Page-Url"); homepage != "" {
		p.More = maps.Clone(p.More)
		if p.More == nil {
			p.More = map[string]any{}
		}
		p.More["homeWeb"] = homepage
	}
	return p, b, nil
}
