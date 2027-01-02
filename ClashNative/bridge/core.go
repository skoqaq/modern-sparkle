package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"go.yaml.in/yaml/v3"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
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
	randomController            bool
	service                     func(string, string) (string, error)
	cmd                         *exec.Cmd
	done                        chan error
	log                         ringLog
	stopping                    atomic.Bool
	unexpectedExit              func()
	trustMu                     sync.Mutex
	trusted                     bool
	trustedEndpoint             string
	trustedSecret               string
	trustedPID                  int
	trustedManaged              bool
}

const (
	controllerPortAttempts = 5
	controllerServiceName  = "CFWNativeMihomo"
)

var errPeerUnverified = errors.New("Mihomo controller peer is not verified")

type controllerPortConflictError struct{ port int }

func (e *controllerPortConflictError) Error() string {
	return fmt.Sprintf("controller port %d is already in use", e.port)
}

func isControllerConflict(err error) bool {
	var target *controllerPortConflictError
	return errors.As(err, &target)
}

func (e *Engine) clearTrusted() {
	e.trustMu.Lock()
	defer e.trustMu.Unlock()
	e.trusted = false
	e.trustedEndpoint = ""
	e.trustedSecret = ""
	e.trustedPID = 0
	e.trustedManaged = false
}

func (e *Engine) markTrusted(endpoint, secret string, pid int, managed bool) {
	e.trustMu.Lock()
	defer e.trustMu.Unlock()
	e.trusted = true
	e.trustedEndpoint = endpoint
	e.trustedSecret = secret
	e.trustedPID = pid
	e.trustedManaged = managed
}

func (e *Engine) ensureTrusted() error {
	e.trustMu.Lock()
	ok := e.trusted && e.trustedEndpoint == e.endpoint && e.trustedSecret == e.secret
	pid := e.trustedPID
	managed := e.trustedManaged
	e.trustMu.Unlock()
	if !ok {
		return errPeerUnverified
	}
	if managed {
		port, err := endpointPort(e.endpoint)
		if err != nil {
			return err
		}
		if err := ensureListenerOwnedByPID(port, pid); err != nil {
			e.clearTrusted()
			return err
		}
		return nil
	}
	if e.cmd == nil || e.cmd.Process == nil || e.cmd.ProcessState != nil {
		e.clearTrusted()
		return errPeerUnverified
	}
	return nil
}

func (e *Engine) request(method, route string, body any) (any, error) {
	var result any
	err := e.requestInto(method, route, body, &result)
	return result, err
}

func (e *Engine) requestInto(method, route string, body, result any) error {
	if err := e.ensureTrusted(); err != nil {
		return err
	}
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
	client := http.Client{
		Timeout:   timeout,
		Transport: localTransport,
		// Never follow redirects: an Authorization bearer must not be
		// replayed to another origin, even a sibling loopback port.
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	res, err := client.Do(req)
	if err != nil {
		// A mid-flight connection reset can mean the verified listener was
		// replaced; drop cached trust so the next call re-verifies ownership.
		if strings.Contains(strings.ToLower(err.Error()), "connection reset") {
			e.clearTrusted()
		}
		return err
	}
	defer res.Body.Close()
	b, err := io.ReadAll(res.Body)
	if err != nil {
		if strings.Contains(strings.ToLower(err.Error()), "connection reset") {
			e.clearTrusted()
		}
		return err
	}
	if res.StatusCode/100 != 2 {
		if res.StatusCode == http.StatusUnauthorized || res.StatusCode/100 == 3 {
			// A 401 or a redirect attempt means the verified listener may
			// have been replaced; drop cached trust so the next call
			// re-verifies ownership before another secret is sent.
			e.clearTrusted()
		}
		return fmt.Errorf("Mihomo %s: %s", res.Status, b)
	}
	if len(b) == 0 {
		return nil
	}
	return json.Unmarshal(b, result)
}

var localTransport = &http.Transport{Proxy: nil, MaxIdleConnsPerHost: 4}

func endpointPort(endpoint string) (int, error) {
	host, portStr, err := net.SplitHostPort(endpoint)
	if err != nil {
		return 0, fmt.Errorf("invalid controller endpoint")
	}
	host = strings.Trim(host, "[]")
	if host != "localhost" {
		ip := net.ParseIP(host)
		if ip == nil || !ip.IsLoopback() {
			return 0, errors.New("controller endpoint must listen on loopback")
		}
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return 0, errors.New("invalid controller port")
	}
	return port, nil
}

func parseNetstatListenerPIDS(stdout string, port int) []int {
	seen := map[int]bool{}
	want := fmt.Sprintf("127.0.0.1:%d", port)
	for _, raw := range strings.Split(stdout, "\n") {
		fields := strings.Fields(strings.TrimSpace(raw))
		if len(fields) < 5 || !strings.EqualFold(fields[0], "TCP") {
			continue
		}
		if fields[1] != want || fields[2] != "0.0.0.0:0" {
			continue
		}
		pid, err := strconv.Atoi(fields[4])
		if err == nil && pid > 0 {
			seen[pid] = true
		}
	}
	// Windows netstat may report IPv6 listeners with brackets; keep IPv4 loopback strict.
	pids := make([]int, 0, len(seen))
	for pid := range seen {
		pids = append(pids, pid)
	}
	sort.Ints(pids)
	return pids
}

func parseProcNetTcpListenerInodes(content string, port int) map[string]bool {
	out := map[string]bool{}
	portHex := fmt.Sprintf("%04X", port)
	for _, raw := range strings.Split(content, "\n") {
		fields := strings.Fields(strings.TrimSpace(raw))
		if len(fields) < 10 || fields[0] == "sl" {
			continue
		}
		if !strings.EqualFold(fields[3], "0A") {
			continue
		}
		local := fields[1]
		idx := strings.LastIndex(local, ":")
		if idx <= 0 || !strings.EqualFold(local[idx+1:], portHex) {
			continue
		}
		addr := strings.ToUpper(local[:idx])
		switch addr {
		case "0100007F", "00000000000000000000000001000000", "0000000000000000FFFF00000100007F":
		default:
			continue
		}
		inode := fields[9]
		if _, err := strconv.ParseUint(inode, 10, 64); err == nil {
			out[inode] = true
		}
	}
	return out
}

func procNetListenerInodes(port int) (map[string]bool, error) {
	inodes := map[string]bool{}
	readable := false
	for _, file := range []string{"/proc/net/tcp", "/proc/net/tcp6"} {
		data, err := os.ReadFile(file)
		if err != nil {
			continue
		}
		readable = true
		for inode := range parseProcNetTcpListenerInodes(string(data), port) {
			inodes[inode] = true
		}
	}
	if !readable {
		return nil, errors.New("cannot verify controller listener: /proc/net/tcp is unavailable")
	}
	return inodes, nil
}

func processOwnsSocketInode(pid int, inodes map[string]bool) bool {
	if len(inodes) == 0 {
		return false
	}
	entries, err := os.ReadDir(fmt.Sprintf("/proc/%d/fd", pid))
	if err != nil {
		return false
	}
	for _, entry := range entries {
		target, err := os.Readlink(filepath.Join(fmt.Sprintf("/proc/%d/fd", pid), entry.Name()))
		if err != nil {
			continue
		}
		if strings.HasPrefix(target, "socket:[") && strings.HasSuffix(target, "]") {
			inode := strings.TrimSuffix(strings.TrimPrefix(target, "socket:["), "]")
			if inodes[inode] {
				return true
			}
		}
	}
	return false
}

func loopbackListenerPIDs(port int) ([]int, error) {
	switch runtime.GOOS {
	case "windows":
		root := os.Getenv("SystemRoot")
		if root == "" {
			root = `C:\Windows`
		}
		netstat := filepath.Join(root, "System32", "netstat.exe")
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, netstat, "-ano", "-p", "TCP").Output()
		if err != nil {
			return nil, fmt.Errorf("verify controller listener: %w", err)
		}
		return parseNetstatListenerPIDS(string(out), port), nil
	case "linux", "android":
		inodes, err := procNetListenerInodes(port)
		if err != nil {
			return nil, err
		}
		if len(inodes) == 0 {
			return []int{}, nil
		}
		entries, err := os.ReadDir("/proc")
		if err != nil {
			return nil, fmt.Errorf("verify controller listener: %w", err)
		}
		pids := []int{}
		for _, entry := range entries {
			if !entry.IsDir() {
				continue
			}
			pid, err := strconv.Atoi(entry.Name())
			if err != nil || pid <= 0 {
				continue
			}
			if processOwnsSocketInode(pid, inodes) {
				pids = append(pids, pid)
			}
		}
		sort.Ints(pids)
		return pids, nil
	default:
		return nil, fmt.Errorf("controller listener ownership verification is unavailable on %s", runtime.GOOS)
	}
}

func ensureListenerOwnedByPID(port, expected int) error {
	pids, err := loopbackListenerPIDs(port)
	if err != nil {
		return err
	}
	if len(pids) == 0 {
		return errPeerUnverified
	}
	if len(pids) == 1 && pids[0] == expected {
		return nil
	}
	return &controllerPortConflictError{port: port}
}

type processIdentity struct {
	Name      string
	ParentPID int
	Path      string
}

func queryProcessIdentity(pid int) (processIdentity, error) {
	switch runtime.GOOS {
	case "linux", "android":
		path, err := os.Readlink(fmt.Sprintf("/proc/%d/exe", pid))
		if err != nil {
			return processIdentity{}, err
		}
		info := processIdentity{Path: path}
		if data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid)); err == nil {
			text := string(data)
			open := strings.Index(text, "(")
			close := strings.LastIndex(text, ")")
			if open >= 0 && close > open {
				info.Name = text[open+1 : close]
				rest := strings.Fields(text[close+1:])
				if len(rest) > 1 {
					info.ParentPID, _ = strconv.Atoi(rest[1])
				}
			}
		}
		return info, nil
	case "windows":
		root := os.Getenv("SystemRoot")
		if root == "" {
			root = `C:\Windows`
		}
		shell := filepath.Join(root, "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
		if _, err := os.Stat(shell); err != nil {
			return processIdentity{}, errors.New("cannot verify process identity: Windows PowerShell is unavailable")
		}
		script := fmt.Sprintf("$p = Get-CimInstance Win32_Process -Filter 'ProcessId=%d'; if ($p) { [Console]::Out.Write(($p.Name + '|' + $p.ParentProcessId + '|' + $p.ExecutablePath)) }", pid)
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, shell, "-NoProfile", "-NonInteractive", "-Command", script).Output()
		if err != nil {
			return processIdentity{}, fmt.Errorf("cannot verify process identity: %w", err)
		}
		text := strings.TrimSpace(string(out))
		if text == "" {
			return processIdentity{}, os.ErrNotExist
		}
		parts := strings.SplitN(text, "|", 3)
		if len(parts) < 2 || parts[0] == "" {
			return processIdentity{}, errors.New("cannot verify process identity: unexpected output")
		}
		ppid, err := strconv.Atoi(parts[1])
		if err != nil {
			return processIdentity{}, errors.New("cannot verify process identity: invalid parent pid")
		}
		info := processIdentity{Name: parts[0], ParentPID: ppid}
		if len(parts) == 3 {
			info.Path = strings.TrimSpace(parts[2])
		}
		return info, nil
	default:
		return processIdentity{}, fmt.Errorf("process identity verification is unavailable on %s", runtime.GOOS)
	}
}

func sameProcessPath(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	norm := func(p string) string {
		if resolved, err := filepath.EvalSymlinks(p); err == nil {
			p = resolved
		}
		abs, err := filepath.Abs(p)
		if err == nil {
			p = abs
		}
		return filepath.ToSlash(p)
	}
	left, right := norm(a), norm(b)
	if runtime.GOOS == "windows" {
		return strings.EqualFold(left, right)
	}
	return left == right
}

func windowsServicePID(name string) int {
	root := os.Getenv("SystemRoot")
	if root == "" {
		root = `C:\Windows`
	}
	sc := filepath.Join(root, "System32", "sc.exe")
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, sc, "queryex", name).Output()
	if err == nil {
		re := regexp.MustCompile(`(?im)^\s*PID\s*:\s*(\d+)`)
		if m := re.FindSubmatch(out); len(m) > 1 {
			if pid, err := strconv.Atoi(string(m[1])); err == nil && pid > 0 {
				return pid
			}
		}
	}
	shell := filepath.Join(root, "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	if _, err := os.Stat(shell); err != nil {
		return 0
	}
	script := fmt.Sprintf("(Get-CimInstance Win32_Service -Filter \"Name='%s'\").ProcessId", name)
	ctx2, cancel2 := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel2()
	out, err = exec.CommandContext(ctx2, shell, "-NoProfile", "-NonInteractive", "-Command", script).Output()
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(out)))
	if err != nil || pid <= 0 {
		return 0
	}
	return pid
}

func verifyManagedControllerPeer(port int, expectedBin, serviceName string) (owned, conflict bool, ownerPID int, err error) {
	pids, err := loopbackListenerPIDs(port)
	if err != nil {
		return false, false, 0, err
	}
	if len(pids) == 0 {
		return false, false, 0, nil
	}
	if len(pids) > 1 {
		return false, true, 0, nil
	}
	pid := pids[0]
	info, err := queryProcessIdentity(pid)
	if err != nil {
		return false, false, 0, err
	}
	if info.Path != "" && sameProcessPath(info.Path, expectedBin) {
		return true, false, pid, nil
	}
	nameMatches := strings.EqualFold(filepath.Base(info.Name), filepath.Base(expectedBin))
	if !nameMatches {
		// With a readable path we can reject immediately; with no path we need
		// the service ancestry check below.
		if info.Path != "" {
			return false, true, 0, nil
		}
		return false, true, 0, nil
	}
	if runtime.GOOS != "windows" {
		if info.Path != "" {
			return false, true, 0, nil
		}
		return false, false, 0, errors.New("cannot verify managed controller executable")
	}
	servicePID := windowsServicePID(serviceName)
	if servicePID <= 0 {
		return false, false, 0, errors.New("cannot verify service process identity")
	}
	if pid == servicePID {
		return true, false, pid, nil
	}
	cur := info
	for depth := 0; depth < 6 && cur.ParentPID > 0; depth++ {
		if cur.ParentPID == servicePID {
			return true, false, pid, nil
		}
		parent, err := queryProcessIdentity(cur.ParentPID)
		if err != nil {
			return false, false, 0, err
		}
		cur = parent
	}
	return false, true, 0, nil
}

func (e *Engine) setup(options ...map[string]any) error {
	var settings map[string]any
	if len(options) > 0 {
		settings = options[0]
	}
	e.clearTrusted()
	e.randomController = true
	if len(options) > 0 && settings != nil {
		if v, ok := settings["randomControllerPort"].(bool); ok && !v {
			e.randomController = false
		}
	}
	var err error
	if e.randomController {
		e.endpoint, err = availablePort()
		if err != nil {
			return err
		}
	} else {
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
	// Security-sensitive switches stay app-owned even if an older/partial
	// settings file omits them: a remote profile must not enable LAN access
	// or TUN on its own.
	if _, ok := app["allow-lan"]; !ok {
		config["allow-lan"] = false
	}
	if !tunEnabled(app) {
		if tun, ok := config["tun"].(map[string]any); ok {
			cloned := make(map[string]any, len(tun)+1)
			for k, v := range tun {
				cloned[k] = v
			}
			cloned["enable"] = false
			config["tun"] = cloned
		}
	}
	// Default DNS fallback applies only when the profile has no usable `dns:`
	// section; an existing profile/subscription dns block is never overwritten.
	ensureDefaultDns(config)
	syncDnsIPv6(config)
	if tunEnabled(app) {
		applyTunOptions(config, app)
	}
	if name := scalar(app, "interfaceName"); name != "" {
		config["interface-name"] = name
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

// ensureDefaultDns injects the minimal DNS fallback only when the profile has
// no usable dns mapping; an existing dns block is left untouched.
func ensureDefaultDns(config map[string]any) {
	if dns, ok := config["dns"].(map[string]any); ok && dns != nil {
		return
	}
	config["dns"] = map[string]any{
		"enable":                  true,
		"nameserver":              []string{"223.5.5.5", "119.29.29.29"},
		"proxy-server-nameserver": []string{"223.5.5.5", "119.29.29.29"},
	}
}

func syncDnsIPv6(config map[string]any) {
	ipv6, ok := config["ipv6"].(bool)
	if !ok {
		return
	}
	dns, _ := config["dns"].(map[string]any)
	cloned := make(map[string]any, len(dns)+1)
	for k, v := range dns {
		cloned[k] = v
	}
	cloned["ipv6"] = ipv6
	config["dns"] = cloned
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
			return backup, errors.Join(err, e.restore(backup))
		}
		if err = e.verifyPort(b); err == nil {
			err = atomicFile(config, b)
		}
		if err != nil {
			return backup, errors.Join(err, e.restore(backup))
		}
		return backup, nil
	}
	if err = atomicFile(config, b); err != nil {
		return backup, err
	}
	if err = e.start(config, b); err != nil {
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
		e.clearTrusted()
		if !e.stopping.Load() && e.unexpectedExit != nil {
			e.unexpectedExit()
		}
		done <- err
	}()
	return done, nil
}

func (e *Engine) expectedCoreVersion() (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, e.bin, "-v")
	quiet(cmd)
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("determine core version: %w", err)
	}
	m := metaBanner.FindSubmatch(out)
	if len(m) < 2 || strings.TrimSpace(string(m[1])) == "" {
		return "", errors.New("determine core version: unexpected banner")
	}
	return string(m[1]), nil
}

func (e *Engine) updateConfigEndpoint(configPath string, b []byte, endpoint string) ([]byte, error) {
	var m map[string]any
	if err := yaml.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	if m == nil {
		m = map[string]any{}
	}
	m["external-controller"] = endpoint
	next, err := yaml.Marshal(m)
	if err != nil {
		return nil, err
	}
	if configPath != "" {
		if err := atomicFile(configPath, next); err != nil {
			return nil, err
		}
	}
	return next, nil
}

func (e *Engine) prepareEndpoint(configPath string, b []byte) ([]byte, error) {
	port, err := endpointPort(e.endpoint)
	if err != nil {
		return nil, err
	}
	if ln, err := net.Listen("tcp4", e.endpoint); err == nil {
		ln.Close()
		return b, nil
	}
	if !e.randomController {
		return nil, &controllerPortConflictError{port: port}
	}
	for i := 0; i < controllerPortAttempts; i++ {
		ep, err := availablePort()
		if err != nil {
			return nil, err
		}
		nextPort, err := endpointPort(ep)
		if err != nil || nextPort == port {
			continue
		}
		ln, err := net.Listen("tcp4", ep)
		if err != nil {
			continue
		}
		ln.Close()
		next, err := e.updateConfigEndpoint(configPath, b, ep)
		if err != nil {
			return nil, err
		}
		e.endpoint = ep
		e.clearTrusted()
		return next, nil
	}
	return nil, errors.New("could not allocate a free controller port")
}

func (e *Engine) start(config string, b []byte) error {
	e.clearTrusted()
	expectedTag, err := e.expectedCoreVersion()
	if err != nil {
		return err
	}
	attempts := 1
	if e.randomController {
		attempts = controllerPortAttempts
	}
	var lastErr error
	for attempt := 1; attempt <= attempts; attempt++ {
		next, err := e.prepareEndpoint(config, b)
		if err != nil {
			return err
		}
		b = next
		err = e.startOnce(config, b, expectedTag)
		if err == nil {
			return nil
		}
		lastErr = err
		e.clearTrusted()
		_ = e.stop()
		if !e.randomController || !isControllerConflict(err) {
			return err
		}
	}
	if lastErr != nil {
		return lastErr
	}
	return errors.New("core controller startup failed")
}

func (e *Engine) startOnce(config string, b []byte, expectedTag string) error {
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
	port, err := endpointPort(e.endpoint)
	if err != nil {
		return err
	}
	limit := time.Now().Add(10 * time.Second)
	for time.Now().Before(limit) {
		select {
		case err := <-done:
			e.cmd = nil
			if pids, perr := loopbackListenerPIDs(port); perr == nil && len(pids) > 0 {
				return &controllerPortConflictError{port: port}
			}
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
		if !e.managed {
			if e.cmd == nil || e.cmd.Process == nil {
				return errors.New("core process is not running")
			}
			pids, err := loopbackListenerPIDs(port)
			if err != nil {
				return err
			}
			if len(pids) == 0 {
				time.Sleep(20 * time.Millisecond)
				continue
			}
			if len(pids) != 1 || pids[0] != e.cmd.Process.Pid {
				return &controllerPortConflictError{port: port}
			}
			e.markTrusted(e.endpoint, e.secret, e.cmd.Process.Pid, false)
		} else {
			owned, conflict, ownerPID, err := verifyManagedControllerPeer(port, e.bin, controllerServiceName)
			if err != nil {
				return err
			}
			if conflict {
				return &controllerPortConflictError{port: port}
			}
			if !owned {
				time.Sleep(20 * time.Millisecond)
				continue
			}
			e.markTrusted(e.endpoint, e.secret, ownerPID, true)
		}
		res, reqErr := e.request("GET", "/version", nil)
		if reqErr != nil {
			e.clearTrusted()
			if strings.Contains(reqErr.Error(), "401") || strings.Contains(strings.ToLower(reqErr.Error()), "unauthorized") {
				return errors.New("Mihomo controller rejected the secret")
			}
			time.Sleep(20 * time.Millisecond)
			continue
		}
		live, _ := res.(map[string]any)
		version, _ := live["version"].(string)
		if strings.TrimSpace(version) == "" {
			e.clearTrusted()
			return errors.New("Mihomo /version response missing version")
		}
		if expectedTag != "" && version != expectedTag {
			e.clearTrusted()
			return fmt.Errorf("Mihomo version mismatch: expected %s, got %s", expectedTag, version)
		}
		if err := e.verifyPort(b); err != nil {
			e.clearTrusted()
			return err
		}
		return nil
	}
	e.clearTrusted()
	return errors.New("core controller startup timed out")
}
func (e *Engine) mixedListenerState(port int) (owned, conflict bool, err error) {
	if e.managed {
		owned, conflict, _, err = verifyManagedControllerPeer(port, e.bin, controllerServiceName)
		return owned, conflict, err
	}
	pids, err := loopbackListenerPIDs(port)
	if err != nil {
		return false, false, err
	}
	if len(pids) == 0 {
		return false, false, nil
	}
	if e.cmd == nil || e.cmd.Process == nil {
		return false, true, nil
	}
	if len(pids) == 1 && pids[0] == e.cmd.Process.Pid {
		return true, false, nil
	}
	return false, true, nil
}

// verifyPort confirms mihomo actually listens on the rendered mixed-port and
// that the listener belongs to our core. A bind failure leaves mihomo alive,
// so checking /configs alone would report a false healthy state.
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
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		owned, conflict, err := e.mixedListenerState(wanted.Port)
		if err != nil {
			return err
		}
		if owned {
			return nil
		}
		if conflict {
			return fmt.Errorf("mixed port %d is already in use", wanted.Port)
		}
		time.Sleep(20 * time.Millisecond)
	}
	return fmt.Errorf("Mihomo could not listen on mixed port %d", wanted.Port)
}

func isMixedPortConflict(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	return strings.Contains(msg, "mixed port") &&
		(strings.Contains(msg, "already in use") || strings.Contains(msg, "could not listen"))
}

func setYAMLMixedPort(b []byte, port int) ([]byte, error) {
	var m map[string]any
	if err := yaml.Unmarshal(b, &m); err != nil {
		return nil, err
	}
	if m == nil {
		m = map[string]any{}
	}
	m["mixed-port"] = port
	return yaml.Marshal(m)
}
func (e *Engine) stop() error {
	e.clearTrusted()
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
