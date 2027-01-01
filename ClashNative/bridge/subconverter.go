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
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()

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
	listenKey := regexp.MustCompile(`(?m)^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')`)
	tokenKey := regexp.MustCompile(`(?m)^[ \t]*api_access_token[ \t]*=[ \t]*"[^"\r\n]*"`)
	if !portKey.Match(prefBytes) || !listenKey.Match(prefBytes) || !tokenKey.Match(prefBytes) {
		return nil, errors.New("pref.toml requires listen, port and api_access_token entries")
	}
	token := make([]byte, 16)
	if _, err := rand.Read(token); err != nil {
		return nil, err
	}
	pref := portKey.ReplaceAllString(string(prefBytes), fmt.Sprintf("port = %d", port))
	pref = listenKey.ReplaceAllString(pref, `listen = "127.0.0.1"`)
	pref = tokenKey.ReplaceAllString(pref, fmt.Sprintf(`api_access_token = "%x"`, token))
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

	client := http.Client{Timeout: 800 * time.Millisecond, Transport: localTransport}
	verURL := fmt.Sprintf("http://127.0.0.1:%d/version", port)
	ready := false
	for i := 0; i < 30; i++ {
		select {
		case err := <-done:
			return nil, fmt.Errorf("subconverter exited early: %v", err)
		default:
		}
		if resp, err := client.Get(verURL); err == nil {
			resp.Body.Close()
			if resp.StatusCode == 200 {
				ready = true
				break
			}
		}
		time.Sleep(150 * time.Millisecond)
	}
	if !ready {
		_ = cmd.Process.Kill()
		<-done
		return nil, errors.New("subconverter startup timed out")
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
