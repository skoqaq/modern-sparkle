package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/hub/route"
	"github.com/metacubex/mihomo/log"
)

const (
	// DefaultAndroidMemLimitMiB is the default Go soft memory limit on Android.
	DefaultAndroidMemLimitMiB = 36
	// DefaultMihomoVersion is used if constant.Version is not overridden via -ldflags.
	DefaultMihomoVersion = "v1.19.36"
)

var (
	coreMu      sync.Mutex
	coreRunning atomic.Bool
)

func init() {
	if C.Version == "" || C.Version == "1.10.0" {
		C.Version = DefaultMihomoVersion
	}
}

// ComputeMemoryLimitBytes converts a user-facing MiB limit into Go runtime bytes.
//   - limitMiB == 0 -> math.MaxInt64 (unlimited)
//   - limitMiB <  0 -> DefaultAndroidMemLimitMiB (36 MiB)
//   - limitMiB >  0 -> limitMiB * 1024 * 1024
func ComputeMemoryLimitBytes(limitMiB int) int64 {
	if limitMiB == 0 {
		return math.MaxInt64
	}
	if limitMiB < 0 {
		limitMiB = DefaultAndroidMemLimitMiB
	}
	return int64(limitMiB) * 1024 * 1024
}

// ApplyMemoryLimit configures Go GC aggressiveness and soft memory limit.
func ApplyMemoryLimit(limitMiB int) int64 {
	debug.SetGCPercent(50)
	return debug.SetMemoryLimit(ComputeMemoryLimitBytes(limitMiB))
}

// ForceGC runs a synchronous garbage collection and returns unused pages to the OS.
func ForceGC() {
	runtime.GC()
	debug.FreeOSMemory()
}

// VersionString reports the pinned Mihomo core and Go runtime version.
func VersionString() string {
	v := C.Version
	if v == "" || v == "1.10.0" {
		v = DefaultMihomoVersion
	}
	return fmt.Sprintf("Mihomo Meta %s %s %s (%s)", v, runtime.GOOS, runtime.GOARCH, runtime.Version())
}

// IsRunning reports whether the embedded Mihomo core is currently active.
func IsRunning() bool {
	return coreRunning.Load()
}

// ValidateConfig checks whether the given YAML configuration file parses cleanly.
func ValidateConfig(homeDir, configPath string) error {
	if homeDir == "" {
		return fmt.Errorf("homeDir is required")
	}
	if configPath == "" {
		return fmt.Errorf("configPath is required")
	}
	absHome, err := filepath.Abs(homeDir)
	if err != nil {
		return fmt.Errorf("invalid homeDir: %w", err)
	}
	absCfg, err := filepath.Abs(configPath)
	if err != nil {
		return fmt.Errorf("invalid configPath: %w", err)
	}
	buf, err := os.ReadFile(absCfg)
	if err != nil {
		return fmt.Errorf("read config %s: %w", absCfg, err)
	}
	if len(buf) == 0 {
		return fmt.Errorf("config file %s is empty", absCfg)
	}
	C.SetHomeDir(absHome)
	C.SetConfig(absCfg)
	if err := config.Init(absHome); err != nil {
		return fmt.Errorf("init config dir: %w", err)
	}
	if _, err := executor.ParseWithBytes(buf); err != nil {
		return fmt.Errorf("parse config: %w", err)
	}
	return nil
}

// applyControllerOverride rebinds the external controller endpoint and secret
// onto the parsed configuration before it is applied. Empty values leave the
// parsed YAML untouched. The Java/Kotlin layer allocates the endpoint and
// secret (ClashVpnService.startVpnSession) and passes them through JNI.
func applyControllerOverride(cfg *config.Config, controllerAddr, secret string) {
	if cfg == nil {
		return
	}
	if cfg.Controller == nil {
		cfg.Controller = &config.Controller{}
	}
	if controllerAddr != "" {
		cfg.Controller.ExternalController = controllerAddr
	}
	if secret != "" {
		cfg.Controller.Secret = secret
	}
}

// applyAndroidTunOverride enforces the Android VPN integration contract
// (PLAN §4.2 android-render-runtime) on the engine side: the tunnel runs on
// the file descriptor created by VpnService.Builder.establish(), so mihomo
// must never create its own device or touch the host routing table. When
// tunFd <= 0 the configuration is left untouched.
func applyAndroidTunOverride(cfg *config.Config, tunFd int) {
	if cfg == nil || cfg.General == nil || tunFd <= 0 {
		return
	}
	tun := &cfg.General.Tun
	tun.Enable = true
	tun.AutoRoute = false
	tun.AutoDetectInterface = false
	tun.AutoRedirect = false
	tun.FileDescriptor = tunFd
}

// StartCore initializes and starts unmodified Mihomo in-process.
func StartCore(homeDir, configPath, controllerAddr, secret string, tunFd, memLimitMiB int) error {
	coreMu.Lock()
	defer coreMu.Unlock()

	if coreRunning.Load() {
		stopCoreLocked()
	}

	if homeDir == "" {
		return fmt.Errorf("homeDir is required")
	}
	if configPath == "" {
		return fmt.Errorf("configPath is required")
	}

	absHome, err := filepath.Abs(homeDir)
	if err != nil {
		return fmt.Errorf("invalid homeDir: %w", err)
	}
	absCfg, err := filepath.Abs(configPath)
	if err != nil {
		return fmt.Errorf("invalid configPath: %w", err)
	}

	buf, err := os.ReadFile(absCfg)
	if err != nil {
		return fmt.Errorf("read runtime config %s: %w", absCfg, err)
	}
	if len(buf) == 0 {
		return fmt.Errorf("runtime config %s is empty", absCfg)
	}

	ApplyMemoryLimit(memLimitMiB)

	C.SetHomeDir(absHome)
	C.SetConfig(absCfg)
	if err := config.Init(absHome); err != nil {
		return fmt.Errorf("init config dir: %w", err)
	}

	cfg, err := executor.ParseWithBytes(buf)
	if err != nil {
		return fmt.Errorf("parse runtime config: %w", err)
	}

	if secret == "" && (cfg.Controller == nil || cfg.Controller.Secret == "") {
		var token [32]byte
		if _, err := rand.Read(token[:]); err != nil {
			return fmt.Errorf("generate controller secret: %w", err)
		}
		secret = fmt.Sprintf("%x", token)
	}
	applyControllerOverride(cfg, controllerAddr, secret)
	applyAndroidTunOverride(cfg, tunFd)
	if cfg.Controller != nil && cfg.Controller.ExternalController != "" {
		host, portStr, splitErr := net.SplitHostPort(cfg.Controller.ExternalController)
		if splitErr == nil && portStr != "0" {
			if host == "" {
				host = "127.0.0.1"
				cfg.Controller.ExternalController = net.JoinHostPort(host, portStr)
			}
			if !isLoopbackHost(host) {
				return fmt.Errorf("controller must listen on loopback: %s", cfg.Controller.ExternalController)
			}
		}
	}

	startLogcatBridge()
	log.Infoln("[ClashModern] Embedded core started (controller=%s, tunFd=%d, memLimitMiB=%d)",
		cfg.Controller.ExternalController, tunFd, memLimitMiB)
	hub.ApplyConfig(cfg)
	log.Infoln("[ClashModern] ApplyConfig done")
	if err := waitForController(cfg.Controller.ExternalController, cfg.Controller.Secret, 5*time.Second); err != nil {
		route.ReCreateServer(&route.Config{})
		executor.Shutdown()
		ForceGC()
		return err
	}
	coreRunning.Store(true)
	return nil
}

func isLoopbackHost(host string) bool {
	host = strings.Trim(strings.ToLower(strings.TrimSpace(host)), "[]")
	if host == "" || host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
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
	pids := make([]int, 0, len(seen))
	for pid := range seen {
		pids = append(pids, pid)
	}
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

func listenerOwnedByCurrentProcess(port int) bool {
	switch runtime.GOOS {
	case "linux", "android":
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
		if !readable || len(inodes) == 0 {
			return false
		}
		entries, err := os.ReadDir("/proc/self/fd")
		if err != nil {
			return false
		}
		for _, entry := range entries {
			target, err := os.Readlink(filepath.Join("/proc/self/fd", entry.Name()))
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
			return false
		}
		for _, pid := range parseNetstatListenerPIDS(string(out), port) {
			if pid == os.Getpid() {
				return true
			}
		}
		return false
	default:
		return false
	}
}

// waitForController polls GET /version until the hub HTTP server is accepting
// connections. hub.ApplyConfig starts the listener asynchronously, so a bind
// failure would otherwise leave coreRunning=true with a dead control plane.
// Before any Authorization header is sent, the OS listener table must show that
// the loopback port is owned by this process (the embedded core runs in-process).
// A zero port (used by unit tests) skips the probe: the OS-assigned port is
// not written back into cfg.
func waitForController(addr, secret string, timeout time.Duration) error {
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil {
		return nil
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port <= 0 {
		return nil
	}
	if host == "" {
		host = "127.0.0.1"
	}
	if !isLoopbackHost(host) {
		return fmt.Errorf("controller %s must listen on loopback", addr)
	}
	url := "http://" + net.JoinHostPort(host, portStr) + "/version"
	client := &http.Client{Timeout: 80 * time.Millisecond}
	expectedVersion := C.Version
	if expectedVersion == "" || expectedVersion == "1.10.0" {
		expectedVersion = DefaultMihomoVersion
	}
	deadline := time.Now().Add(timeout)
	var last error
	for time.Now().Before(deadline) {
		if !listenerOwnedByCurrentProcess(port) {
			last = fmt.Errorf("controller %s listener is not owned by this process", addr)
			time.Sleep(50 * time.Millisecond)
			continue
		}
		req, reqErr := http.NewRequest(http.MethodGet, url, nil)
		if reqErr != nil {
			return reqErr
		}
		if secret != "" {
			req.Header.Set("Authorization", "Bearer "+secret)
		}
		resp, doErr := client.Do(req)
		if doErr == nil {
			body, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				var info struct {
					Version string `json:"version"`
					Meta    bool   `json:"meta"`
				}
				if err := json.Unmarshal(body, &info); err != nil {
					last = fmt.Errorf("controller %s invalid /version response", addr)
				} else if strings.TrimSpace(info.Version) == "" {
					last = fmt.Errorf("controller %s /version missing version", addr)
				} else if expectedVersion != "" && info.Version != expectedVersion {
					return fmt.Errorf("controller %s version mismatch: expected %s, got %s", addr, expectedVersion, info.Version)
				} else {
					return nil
				}
			} else if resp.StatusCode == http.StatusUnauthorized {
				return fmt.Errorf("controller %s rejected secret", addr)
			} else {
				last = fmt.Errorf("controller %s: HTTP %d", addr, resp.StatusCode)
			}
		} else {
			last = doErr
		}
		time.Sleep(50 * time.Millisecond)
	}
	if last == nil {
		last = fmt.Errorf("controller %s did not become ready", addr)
	}
	return fmt.Errorf("controller %s not ready: %w", addr, last)
}

// StopCore gracefully shuts down the embedded Mihomo core and releases memory.
func StopCore() {
	coreMu.Lock()
	defer coreMu.Unlock()
	stopCoreLocked()
}

func stopCoreLocked() {
	if !coreRunning.Load() {
		return
	}
	route.ReCreateServer(&route.Config{})
	executor.Shutdown()
	coreRunning.Store(false)
	ForceGC()
}
