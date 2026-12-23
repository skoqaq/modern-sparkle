package main

import (
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strconv"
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
	DefaultMihomoVersion = "v1.19.35"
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

	applyControllerOverride(cfg, controllerAddr, secret)
	applyAndroidTunOverride(cfg, tunFd)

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

// waitForController polls GET /version until the hub HTTP server is accepting
// connections. hub.ApplyConfig starts the listener asynchronously, so a bind
// failure would otherwise leave coreRunning=true with a dead control plane.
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
	url := "http://" + net.JoinHostPort(host, portStr) + "/version"
	client := &http.Client{Timeout: 80 * time.Millisecond}
	deadline := time.Now().Add(timeout)
	var last error
	for time.Now().Before(deadline) {
		req, reqErr := http.NewRequest(http.MethodGet, url, nil)
		if reqErr != nil {
			return reqErr
		}
		if secret != "" {
			req.Header.Set("Authorization", "Bearer "+secret)
		}
		resp, doErr := client.Do(req)
		if doErr == nil {
			_, _ = io.Copy(io.Discard, resp.Body)
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return nil
			}
			if resp.StatusCode == http.StatusUnauthorized {
				return fmt.Errorf("controller %s rejected secret", addr)
			}
			last = fmt.Errorf("controller %s: HTTP %d", addr, resp.StatusCode)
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
