package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"go.yaml.in/yaml/v3"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type ringLog struct {
	sync.Mutex
	lines []string
}

func (r *ringLog) Write(b []byte) (int, error) {
	r.Lock()
	defer r.Unlock()
	r.lines = append(r.lines, string(b))
	if len(r.lines) > 5000 {
		r.lines = append([]string(nil), r.lines[len(r.lines)-5000:]...)
	}
	return len(b), nil
}
func (r *ringLog) read() []string { r.Lock(); defer r.Unlock(); return append([]string{}, r.lines...) }

type Engine struct {
	home, bin, endpoint, secret string
	managed                     bool
	service                     func(string, string) (string, error)
	cmd                         *exec.Cmd
	done                        chan error
	log                         ringLog
	stopping                    atomic.Bool
	unexpectedExit              func()
}

func (e *Engine) request(method, route string, body any) (any, error) {
	var result any
	err := e.requestInto(method, route, body, &result)
	return result, err
}

func (e *Engine) requestInto(method, route string, body, result any) error {
	var in io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		in = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, "http://"+e.endpoint+route, in)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+e.secret)
	req.Header.Set("Content-Type", "application/json")
	timeout := 12 * time.Second
	if strings.Contains(route, "/delay?") {
		timeout = 65 * time.Second
	}
	client := http.Client{Timeout: timeout, Transport: localTransport}
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	b, err := io.ReadAll(res.Body)
	if err != nil {
		return err
	}
	if res.StatusCode/100 != 2 {
		return fmt.Errorf("Mihomo %s: %s", res.Status, b)
	}
	if len(b) == 0 {
		return nil
	}
	return json.Unmarshal(b, result)
}

var localTransport = &http.Transport{Proxy: nil, MaxIdleConnsPerHost: 4}

func (e *Engine) setup(options ...map[string]any) error {
	var settings map[string]any
	if len(options) > 0 {
		settings = options[0]
	}
	var err error
	e.endpoint, err = availablePort()
	if err != nil {
		return err
	}
	if settings["randomControllerPort"] == false {
		e.endpoint = "127.0.0.1:9090"
	}
	e.secret = scalar(settings, "coreSecret")
	if e.secret == "" {
		e.secret = newSecret()
	}
	return nil
}
func (e *Engine) render(profile map[string]any, app map[string]any, profiles ...Profile) ([]byte, error) {
	config := map[string]any{"rules": []string{"MATCH,DIRECT"}}
	for k, v := range profile {
		config[k] = v
	}
	if app["mixinEnabled"] == true {
		if app["mixinType"] == "JavaScript" {
			var p Profile
			if len(profiles) > 0 {
				p = profiles[0]
			}
			b, err := yaml.Marshal(config)
			if err != nil {
				return nil, err
			}
			result, err := script(e.home, "mixin", scalar(app, "mixinJsText"), "parse", map[string]any{"name": p.Name, "url": p.URL, "content": string(b)})
			if err != nil {
				return nil, err
			}
			raw, err := yamlResult(result)
			if err != nil {
				return nil, err
			}
			config, err = decodeMapping(raw)
			if err != nil {
				return nil, err
			}
		} else if text, ok := app["mixin"].(string); ok && text != "" {
			m, err := decodeMapping([]byte(text))
			if err != nil {
				return nil, err
			}
			if sub, ok := m["mixin"].(map[string]any); ok {
				m = sub
			}
			mergeMap(config, m)
		}
	}
	for _, k := range []string{"mixed-port", "allow-lan", "ipv6", "mode", "log-level", "bind-address", "tun"} {
		if v, ok := app[k]; ok {
			config[k] = v
		}
	}
	if name := scalar(app, "interfaceName"); name != "" {
		config["interface-name"] = name
	}
	if tunEnabled(app) {
		applyTunOptions(config, app)
	}
	config["external-controller"] = e.endpoint
	config["secret"] = e.secret
	delete(config, "external-controller-pipe")
	delete(config, "external-controller-unix")
	delete(config, "external-controller-tls")
	if err := selectTapInterface(config); err != nil {
		return nil, err
	}
	return yaml.Marshal(config)
}
func (e *Engine) validate(b []byte) error {

	pending, err := os.CreateTemp(e.home, "apply-*.yaml")
	if err != nil {
		return err
	}
	defer os.Remove(pending.Name())
	if _, err = pending.Write(b); err != nil {
		pending.Close()
		return err
	}
	if err = pending.Close(); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	test := exec.CommandContext(ctx, e.bin, "-t", "-d", e.home, "-f", pending.Name())
	quiet(test)
	if out, err := test.CombinedOutput(); err != nil {
		return fmt.Errorf("configuration validation: %s (%w)", out, err)
	}
	return nil
}

type runtimeBackup struct {
	running bool
	body    []byte
}

func (e *Engine) restore(backup runtimeBackup) error {
	config := filepath.Join(e.home, "runtime.yaml")
	if backup.running {
		if backup.body == nil {
			return errors.New("previous runtime.yaml unavailable")
		}
		if _, err := e.request("PUT", "/configs?force=true", map[string]string{"payload": string(backup.body)}); err != nil {
			return err
		}
		if err := e.verifyPort(backup.body); err != nil {
			return err
		}
	} else if err := e.stop(); err != nil {
		return err
	}
	if backup.body == nil {
		return os.Remove(config)
	}
	return atomicFile(config, backup.body)
}

func (e *Engine) apply(b []byte) (runtimeBackup, error) {
	config := filepath.Join(e.home, "runtime.yaml")
	body, err := previousFile(config)
	if err != nil {
		return runtimeBackup{}, err
	}
	if e.cmd != nil {
		select {
		case <-e.done:
			e.cmd = nil
		default:
		}
	}
	running := e.cmd != nil
	if e.managed {
		_, probeErr := e.request("GET", "/version", nil)
		running = probeErr == nil
	}
	backup := runtimeBackup{running: running, body: body}
	if running {
		if err := e.validate(b); err != nil {
			return backup, err
		}
		if _, err := e.request("PUT", "/configs?force=true", map[string]string{"payload": string(b)}); err != nil {
			return backup, err
		}
		if err = e.verifyPort(b); err == nil {
			err = atomicFile(config, b)
		}
	} else {
		if err = atomicFile(config, b); err != nil {
			return backup, err
		}
		err = e.start(config, b)
	}
	if err != nil {
		return backup, errors.Join(err, e.restore(backup))
	}
	return backup, nil
}

func (e *Engine) spawnLocal(config string) (chan error, error) {
	cmd := exec.Command(e.bin, "-d", e.home, "-f", config)
	quiet(cmd)
	cmd.Stdout = &e.log
	cmd.Stderr = &e.log
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	e.cmd = cmd
	e.done = make(chan error, 1)
	e.stopping.Store(false)
	done := e.done
	go func() {
		err := cmd.Wait()
		if !e.stopping.Load() && e.unexpectedExit != nil {
			e.unexpectedExit()
		}
		done <- err
	}()
	return done, nil
}

func (e *Engine) start(config string, b []byte) error {
	var done chan error
	if e.managed {
		if _, err := e.service("service-start", e.bin); err != nil {
			_, _ = e.log.Write([]byte("SERVICE_START_ERR (falling back to local): " + err.Error() + "\n"))
			_ = e.stop()
			e.managed = false
		}
	}
	if !e.managed {
		localDone, err := e.spawnLocal(config)
		if err != nil {
			return err
		}
		done = localDone
	}
	limit := time.Now().Add(10 * time.Second)
	for time.Now().Before(limit) {
		select {
		case err := <-done:
			e.cmd = nil
			lines := e.log.read()
			if len(lines) > 8 {
				lines = lines[len(lines)-8:]
			}
			tail := strings.TrimSpace(strings.Join(lines, ""))
			if tail != "" {
				return fmt.Errorf("core stopped: %s (%v)", tail, err)
			}
			return fmt.Errorf("core stopped: %v", err)
		default:
		}
		if _, err := e.request("GET", "/version", nil); err == nil {
			return e.verifyPort(b)
		}
		time.Sleep(20 * time.Millisecond)
	}
	return errors.New("core controller startup timed out")
}
func (e *Engine) verifyPort(b []byte) error {
	var wanted struct {
		Port int `yaml:"mixed-port"`
	}
	if err := yaml.Unmarshal(b, &wanted); err != nil {
		return err
	}
	if wanted.Port == 0 {
		return nil
	}
	for i := 0; i < 10; i++ {
		config, err := e.request("GET", "/configs", nil)
		if err != nil {
			return err
		}
		m, _ := config.(map[string]any)
		if m["mixed-port"] == float64(wanted.Port) {
			return nil
		}
		time.Sleep(20 * time.Millisecond)
	}
	return fmt.Errorf("Mihomo could not listen on mixed port %d", wanted.Port)
}
func (e *Engine) stop() error {
	if e.managed {
		_, err := e.service("service-stop", "")
		return err
	}
	if e.cmd == nil {
		return nil
	}
	e.stopping.Store(true)
	select {
	case <-e.done:
	default:
		if err := e.cmd.Process.Kill(); err != nil && !errors.Is(err, os.ErrProcessDone) {
			e.stopping.Store(false)
			return err
		}
		<-e.done
	}
	e.cmd = nil
	return nil
}
func (e *Engine) restoreChoices(p Profile) {
	choices, _ := p.More["selected"].([]any)
	var wg sync.WaitGroup
	for _, item := range choices {
		m, _ := item.(map[string]any)
		name, _ := m["name"].(string)
		now, _ := m["now"].(string)
		if name != "" && now != "" {
			wg.Add(1)
			go func(group, target string) {
				defer wg.Done()
				_, _ = e.request("PUT", "/proxies/"+url.PathEscape(group), map[string]string{"name": target})
			}(name, now)
		}
	}
	wg.Wait()
}

func mergeMap(dest, src map[string]any) {
	for k, v := range src {
		if sm, ok := v.(map[string]any); ok {
			if dm, ok := dest[k].(map[string]any); ok {
				mergeMap(dm, sm)
				continue
			}
		}
		dest[k] = v
	}
}
