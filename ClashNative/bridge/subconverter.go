package main

import (
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

type subconverterManager struct {
	mu   sync.Mutex
	cmd  *exec.Cmd
	done chan error
	port int
}

func (a *App) subconverterAssetDir() string {
	exeDir := filepath.Dir(a.bundled)
	binName := "subconverter"
	if runtime.GOOS == "windows" {
		binName += ".exe"
	}
	var candidates []string
	if envDir := strings.TrimSpace(os.Getenv("CFW_SUBCONVERTER_DIR")); envDir != "" {
		candidates = append(candidates, envDir)
	}
	candidates = append(candidates,
		filepath.Join(exeDir, "subconverter"),
		filepath.Join(filepath.Dir(exeDir), "subconverter"),
	)
	if runtime.GOOS == "windows" {
		if pf := os.Getenv("ProgramFiles"); pf != "" {
			candidates = append(candidates, filepath.Join(pf, "CFW Subconverter"))
		}
	} else {
		candidates = append(candidates, "/opt/cfw-subconverter")
	}
	for _, c := range candidates {
		if c == "" {
			continue
		}
		if info, err := os.Stat(filepath.Join(c, "pref.toml")); err != nil || !info.Mode().IsRegular() {
			continue
		}
		if info, err := os.Stat(filepath.Join(c, binName)); err == nil && info.Mode().IsRegular() {
			return c
		}
	}
	return ""
}

func copyTree(src, dst string) error {
	src, err := filepath.EvalSymlinks(src)
	if err != nil {
		return err
	}
	work, err := os.Stat(dst)
	if err != nil {
		return err
	}
	return filepath.WalkDir(src, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			info, err := d.Info()
			if err != nil {
				return err
			}
			if os.SameFile(info, work) {
				return errors.New("subconverter work directory is inside its source")
			}
			return os.MkdirAll(target, 0700)
		}
		in, err := os.Open(path)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0700)
		if err != nil {
			return err
		}
		if _, err = io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		return out.Close()
	})
}

func buildSubconverterConvertURL(backend, target, rawURL string) (string, error) {
	if strings.TrimSpace(backend) == "" {
		return "", errors.New("invalid subconverter backend")
	}
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return "", errors.New("empty subscription URL")
	}
	target = strings.TrimSpace(target)
	if target == "" {
		target = "clash"
	}
	return backend + "target=" + url.QueryEscape(target) + "&url=" + url.QueryEscape(rawURL), nil
}

func (a *App) profilesConvertDownload(q Args) (any, error) {
	st := a.subconverterStatus()
	backend, _ := st["backend"].(string)
	if backend == "" {
		info, err := a.startSubconverter()
		if err != nil {
			return nil, err
		}
		backend, _ = info["backend"].(string)
	}
	convertURL, err := buildSubconverterConvertURL(backend, q.Key, q.URL)
	if err != nil {
		return nil, err
	}
	return a.writeProfile("download", Args{URL: convertURL, Name: q.Name})
}

func (a *App) subconverterStatus() map[string]any {
	a.subconv.mu.Lock()
	defer a.subconv.mu.Unlock()
	running := false
	if a.subconv.cmd != nil {
		select {
		case <-a.subconv.done:
			a.subconv.cmd = nil
			a.subconv.port = 0
		default:
			running = true
		}
	}
	if !running {
		return map[string]any{"running": false, "available": a.subconverterAssetDir() != ""}
	}
	return map[string]any{
		"running":   true,
		"available": true,
		"port":      a.subconv.port,
		"url":       fmt.Sprintf("http://127.0.0.1:%d/", a.subconv.port),
		"backend":   fmt.Sprintf("http://127.0.0.1:%d/sub?", a.subconv.port),
	}
}

const subconverterAttempts = 5

type subconverterConflictError struct{ port int }

func (e *subconverterConflictError) Error() string {
	return fmt.Sprintf("subconverter loopback port %d is already in use", e.port)
}

func subconverterAuthenticate(client http.Client, port int, token string) (ok, retryable bool, err error) {
	target := fmt.Sprintf("http://127.0.0.1:%d/flushcache?token=%s", port, url.QueryEscape(token))
	resp, err := client.Get(target)
	if err != nil {
		return false, true, nil
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	switch resp.StatusCode {
	case http.StatusOK:
		if strings.TrimSpace(string(body)) == "done" {
			return true, false, nil
		}
		return false, false, errors.New("subconverter authentication handshake failed")
	case http.StatusUnauthorized, http.StatusForbidden:
		return false, false, errors.New("subconverter rejected authentication token")
	case http.StatusNotFound:
		return false, false, errors.New("subconverter does not support authenticated handshake")
	default:
		return false, false, fmt.Errorf("subconverter authentication handshake failed (HTTP %d)", resp.StatusCode)
	}
}

func pingSubconverterVersion(client http.Client, port int) bool {
	resp, err := client.Get(fmt.Sprintf("http://127.0.0.1:%d/version", port))
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	return resp.StatusCode == http.StatusOK
}

func (a *App) startSubconverter() (map[string]any, error) {
	a.subconv.mu.Lock()
	defer a.subconv.mu.Unlock()
	if a.subconv.cmd != nil {
		select {
		case <-a.subconv.done:
			a.subconv.cmd = nil
			a.subconv.port = 0
		default:
			return map[string]any{
				"running": true,
				"port":    a.subconv.port,
				"url":     fmt.Sprintf("http://127.0.0.1:%d/", a.subconv.port),
				"backend": fmt.Sprintf("http://127.0.0.1:%d/sub?", a.subconv.port),
			}, nil
		}
	}
	src := a.subconverterAssetDir()
	if src == "" {
		return nil, errors.New("subconverter assets are unavailable")
	}
	binName := "subconverter"
	if runtime.GOOS == "windows" {
		binName += ".exe"
	}
	if _, err := os.Stat(filepath.Join(src, binName)); err != nil {
		return nil, fmt.Errorf("missing %s in %s", binName, src)
	}
	var lastErr error
	for attempt := 1; attempt <= subconverterAttempts; attempt++ {
		info, err := a.startSubconverterAttempt(src, binName)
		if err == nil {
			return info, nil
		}
		lastErr = err
		var conflict *subconverterConflictError
		if !errors.As(err, &conflict) || attempt == subconverterAttempts {
			return nil, err
		}
	}
	return nil, lastErr
}

func (a *App) startSubconverterAttempt(src, binName string) (map[string]any, error) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	check, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return nil, &subconverterConflictError{port: port}
	}
	check.Close()

	work, err := os.MkdirTemp(a.root, "subconverter-run-")
	if err != nil {
		return nil, err
	}
	started := false
	defer func() {
		if !started {
			_ = os.RemoveAll(work)
		}
	}()
	if err := copyTree(src, work); err != nil {
		return nil, err
	}
	prefPath := filepath.Join(work, "pref.toml")
	prefBytes, err := os.ReadFile(prefPath)
	if err != nil {
		return nil, err
	}
	portKey := regexp.MustCompile(`(?m)^[ \t]*port[ \t]*=[ \t]*\d+`)
	listenRegex := regexp.MustCompile(`(?m)^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')`)
	tokenKey := regexp.MustCompile(`(?m)^[ \t]*api_access_token[ \t]*=[ \t]*"[^"\r\n]*"`)
	apiModeKey := regexp.MustCompile(`(?m)^[ \t]*api_mode[ \t]*=[ \t]*(true|false)[ \t]*$`)
	managedPrefixKey := regexp.MustCompile(`(?m)^([ \t]*managed_config_prefix[ \t]*=[ \t]*")http://127\.0\.0\.1:\d+(")`)
	if !portKey.Match(prefBytes) || !listenRegex.Match(prefBytes) || !tokenKey.Match(prefBytes) || !apiModeKey.Match(prefBytes) {
		return nil, errors.New("pref.toml requires listen, port, api_access_token and api_mode entries")
	}
	token := make([]byte, 32)
	if _, err := rand.Read(token); err != nil {
		return nil, err
	}
	tokenHex := fmt.Sprintf("%x", token)
	pref := portKey.ReplaceAllString(string(prefBytes), fmt.Sprintf("port = %d", port))
	pref = listenRegex.ReplaceAllString(pref, `listen = "127.0.0.1"`)
	pref = tokenKey.ReplaceAllString(pref, fmt.Sprintf(`api_access_token = "%s"`, tokenHex))
	// api_mode=false registers unauthenticated /get and /getlocal endpoints.
	pref = apiModeKey.ReplaceAllString(pref, "api_mode = true")
	pref = managedPrefixKey.ReplaceAllString(pref, fmt.Sprintf(`$1http://127.0.0.1:%d$2`, port))
	if err := os.WriteFile(prefPath, []byte(pref), 0600); err != nil {
		return nil, err
	}
	webDir := filepath.Join(work, "web")
	if _, err := os.Stat(webDir); err == nil {
		cfg := fmt.Sprintf("window.__SUB_WEB_CONFIG__ = { VITE_SUBCONVERTER_DEFAULT_BACKEND: \"http://127.0.0.1:%d/sub?\", VITE_MYURLS_API: \"\", VITE_CONFIG_UPLOAD_API: \"\" };\n", port)
		if err := os.WriteFile(filepath.Join(webDir, "config.js"), []byte(cfg), 0600); err != nil {
			return nil, err
		}
	}
	cmd := exec.Command(filepath.Join(work, binName))
	quiet(cmd)
	cmd.Dir = work
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	done := make(chan error, 1)
	started = true
	go func() {
		err := cmd.Wait()
		_ = os.RemoveAll(work)
		done <- err
	}()
	killAndWait := func() {
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
		<-done
	}
	exitErr := func(waitErr error) error {
		if pids, perr := loopbackListenerPIDs(port); perr == nil && len(pids) > 0 {
			return &subconverterConflictError{port: port}
		}
		return fmt.Errorf("subconverter exited early: %v", waitErr)
	}

	client := http.Client{
		Timeout:   800 * time.Millisecond,
		Transport: localTransport,
		// Never follow redirects: the token must not be replayed to
		// another origin during the handshake.
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	limit := time.Now().Add(6 * time.Second)
	for time.Now().Before(limit) {
		select {
		case waitErr := <-done:
			return nil, exitErr(waitErr)
		default:
		}
		if cmd.Process == nil {
			return nil, errors.New("subconverter process is not running")
		}
		pids, err := loopbackListenerPIDs(port)
		if err != nil {
			killAndWait()
			return nil, err
		}
		if len(pids) > 0 && (len(pids) != 1 || pids[0] != cmd.Process.Pid) {
			killAndWait()
			return nil, &subconverterConflictError{port: port}
		}
		if len(pids) == 1 && pids[0] == cmd.Process.Pid {
			ok, retryable, authErr := subconverterAuthenticate(client, port, tokenHex)
			if authErr != nil {
				killAndWait()
				return nil, authErr
			}
			if ok {
				select {
				case waitErr := <-done:
					return nil, exitErr(waitErr)
				default:
				}
				if pingSubconverterVersion(client, port) {
					select {
					case waitErr := <-done:
						return nil, exitErr(waitErr)
					default:
					}
					// Re-verify listener ownership after the authenticated
					// handshake: an impostor that answered 200 during the
					// race is rejected here before the port is reported
					// ready. CheckRedirect on the client keeps the token
					// from leaking to another origin via a redirect.
					after, err := loopbackListenerPIDs(port)
					if err != nil {
						killAndWait()
						return nil, err
					}
					if len(after) != 1 || after[0] != cmd.Process.Pid {
						killAndWait()
						return nil, &subconverterConflictError{port: port}
					}
					a.subconv.cmd = cmd
					a.subconv.done = done
					a.subconv.port = port
					return map[string]any{
						"running": true,
						"port":    port,
						"url":     fmt.Sprintf("http://127.0.0.1:%d/", port),
						"backend": fmt.Sprintf("http://127.0.0.1:%d/sub?", port),
					}, nil
				}
			} else if !retryable {
				killAndWait()
				return nil, errors.New("subconverter authentication failed")
			}
		}
		select {
		case waitErr := <-done:
			return nil, exitErr(waitErr)
		case <-time.After(50 * time.Millisecond):
		}
	}
	killAndWait()
	return nil, errors.New("subconverter startup timed out")
}

func (a *App) stopSubconverter() {
	a.subconv.mu.Lock()
	defer a.subconv.mu.Unlock()
	if a.subconv.cmd != nil {
		select {
		case <-a.subconv.done:
		default:
			_ = a.subconv.cmd.Process.Kill()
			<-a.subconv.done
		}
		a.subconv.cmd = nil
		a.subconv.port = 0
	}
}
