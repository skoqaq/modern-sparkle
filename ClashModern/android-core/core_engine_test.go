package main

import (
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/profile/cachefile"
	"github.com/metacubex/mihomo/hub/executor"
)

func TestComputeMemoryLimitBytes(t *testing.T) {
	if got := ComputeMemoryLimitBytes(-1); got != DefaultAndroidMemLimitMiB*1024*1024 {
		t.Fatalf("negative limit should default to %d MiB, got %d", DefaultAndroidMemLimitMiB, got)
	}
	if got := ComputeMemoryLimitBytes(0); got != math.MaxInt64 {
		t.Fatalf("zero limit should be unlimited (MaxInt64), got %d", got)
	}
	if got := ComputeMemoryLimitBytes(48); got != 48*1024*1024 {
		t.Fatalf("48 MiB mismatch: got %d", got)
	}
	if DefaultAndroidMemLimitMiB != 36 {
		t.Fatalf("PLAN §3.2(4) pins the Android default soft memory limit at 36 MiB, got %d", DefaultAndroidMemLimitMiB)
	}
}

func TestApplyMemoryLimitAndForceGC(t *testing.T) {
	prevLimit := debug.SetMemoryLimit(-1)
	prevGOGC := debug.SetGCPercent(-1)
	t.Cleanup(func() {
		debug.SetMemoryLimit(prevLimit)
		debug.SetGCPercent(prevGOGC)
	})

	ApplyMemoryLimit(36)
	if current := debug.SetMemoryLimit(-1); current != 36*1024*1024 {
		t.Fatalf("expected 36 MiB limit, got %d", current)
	}
	if gogc := debug.SetGCPercent(50); gogc != 50 {
		t.Fatalf("ApplyMemoryLimit must pin GOGC to 50 (return of SetGCPercent(50) is the previous value), got %d", gogc)
	}

	ApplyMemoryLimit(0)
	if unlimited := debug.SetMemoryLimit(-1); unlimited != math.MaxInt64 {
		t.Fatalf("expected MaxInt64 for unlimited, got %d", unlimited)
	}
	if gogc := debug.SetGCPercent(50); gogc != 50 {
		t.Fatalf("ApplyMemoryLimit(0) must keep GOGC at 50, got %d", gogc)
	}

	ForceGC()
}

func TestVersionString(t *testing.T) {
	v := VersionString()
	if !strings.Contains(v, "Mihomo Meta") || !strings.Contains(v, DefaultMihomoVersion) {
		t.Fatalf("unexpected VersionString: %q (want %s)", v, DefaultMihomoVersion)
	}
}

func TestWaitForControllerSkipsZeroAndInvalid(t *testing.T) {
	if err := waitForController("127.0.0.1:0", "s", 150*time.Millisecond); err != nil {
		t.Fatalf("port 0 should skip the probe: %v", err)
	}
	if err := waitForController("not-a-host-port", "s", 150*time.Millisecond); err != nil {
		t.Fatalf("invalid addr should skip the probe: %v", err)
	}
}

func TestWaitForControllerTimesOut(t *testing.T) {
	err := waitForController("127.0.0.1:1", "s", 200*time.Millisecond)
	if err == nil {
		t.Fatal("expected timeout against a closed port")
	}
}

func TestStartCoreWaitsForController(t *testing.T) {
	tmp := t.TempDir()
	t.Cleanup(func() {
		if cf := cachefile.Cache(); cf != nil && cf.DB != nil {
			_ = cf.Close()
		}
	})
	cfgPath := filepath.Join(tmp, "runtime.yaml")
	cfgYaml := `
mixed-port: 0
mode: rule
log-level: warning
external-controller: 127.0.0.1:0
secret: "probe-secret"
proxies:
  - name: direct-out
    type: direct
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DIRECT
rules:
  - MATCH,DIRECT
`
	if err := os.WriteFile(cfgPath, []byte(cfgYaml), 0o600); err != nil {
		t.Fatalf("write config: %v", err)
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	addr := ln.Addr().String()
	_ = ln.Close()

	if err := StartCore(tmp, cfgPath, addr, "probe-secret", 0, 36); err != nil {
		t.Fatalf("StartCore: %v", err)
	}
	t.Cleanup(StopCore)

	req, err := http.NewRequest(http.MethodGet, "http://"+addr+"/version", nil)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Authorization", "Bearer probe-secret")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("GET /version: %v", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /version HTTP %d: %s", resp.StatusCode, body)
	}
	if !strings.Contains(string(body), "meta") && !strings.Contains(string(body), "version") {
		t.Fatalf("unexpected /version body: %s", body)
	}
}

func TestAndroidTunAndControllerOverride(t *testing.T) {
	cfgYaml := `
mixed-port: 0
mode: rule
log-level: warning
external-controller: 127.0.0.1:19090
secret: "parsed-secret"
tun:
  enable: true
  stack: system
  auto-route: true
  auto-detect-interface: true
  auto-redirect: true
proxies:
  - name: direct-out
    type: direct
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DIRECT
rules:
  - MATCH,DIRECT
`
	cfg, err := executor.ParseWithBytes([]byte(cfgYaml))
	if err != nil {
		t.Fatalf("parse config: %v", err)
	}

	// tunFd <= 0 must leave the parsed configuration untouched.
	applyAndroidTunOverride(cfg, 0)
	if !cfg.General.Tun.Enable || !cfg.General.Tun.AutoRoute ||
		!cfg.General.Tun.AutoDetectInterface || !cfg.General.Tun.AutoRedirect ||
		cfg.General.Tun.FileDescriptor != 0 {
		t.Fatalf("tunFd=0 must not mutate tun config: %+v", cfg.General.Tun)
	}

	// Engine-side enforcement of PLAN §4.2 android-render-runtime: the
	// tunnel runs on the VpnService-owned file descriptor and mihomo must
	// not manage routes or interfaces itself.
	applyAndroidTunOverride(cfg, 4242)
	tun := &cfg.General.Tun
	if !tun.Enable || tun.AutoRoute || tun.AutoDetectInterface || tun.AutoRedirect {
		t.Fatalf("android tun override must force enable/auto-route/auto-detect-interface/auto-redirect: %+v", tun)
	}
	if tun.FileDescriptor != 4242 {
		t.Fatalf("expected tun file-descriptor 4242, got %d", tun.FileDescriptor)
	}

	// Empty overrides leave the parsed controller values untouched.
	applyControllerOverride(cfg, "", "")
	if cfg.Controller.ExternalController != "127.0.0.1:19090" || cfg.Controller.Secret != "parsed-secret" {
		t.Fatalf("empty controller override must not mutate config: endpoint=%q secret=%q",
			cfg.Controller.ExternalController, cfg.Controller.Secret)
	}

	// ClashVpnService allocates a loopback endpoint + random secret and
	// passes them through JNI; they must win over the parsed YAML.
	applyControllerOverride(cfg, "127.0.0.1:0", "jni-secret")
	if cfg.Controller.ExternalController != "127.0.0.1:0" || cfg.Controller.Secret != "jni-secret" {
		t.Fatalf("controller override mismatch: endpoint=%q secret=%q",
			cfg.Controller.ExternalController, cfg.Controller.Secret)
	}

	applyAndroidTunOverride(nil, 4242)
	applyControllerOverride(nil, "127.0.0.1:0", "x")
}

func TestValidateAndStartStopCore(t *testing.T) {
	tmp := t.TempDir()
	t.Cleanup(func() {
		if cf := cachefile.Cache(); cf != nil && cf.DB != nil {
			_ = cf.Close()
		}
	})
	cfgPath := filepath.Join(tmp, "runtime.yaml")
	cfgYaml := `
mixed-port: 0
mode: rule
log-level: warning
external-controller: 127.0.0.1:0
secret: "unit-test-secret"
proxies:
  - name: direct-out
    type: direct
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - DIRECT
rules:
  - MATCH,DIRECT
`
	if err := os.WriteFile(cfgPath, []byte(cfgYaml), 0o600); err != nil {
		t.Fatalf("write config: %v", err)
	}

	if err := ValidateConfig(tmp, cfgPath); err != nil {
		t.Fatalf("ValidateConfig failed: %v", err)
	}

	if err := ValidateConfig(tmp, filepath.Join(tmp, "missing.yaml")); err == nil {
		t.Fatalf("expected error for missing config")
	}

	if err := StartCore(tmp, cfgPath, "127.0.0.1:0", "unit-test-secret", 0, 36); err != nil {
		t.Fatalf("StartCore failed: %v", err)
	}
	if !IsRunning() {
		t.Fatalf("expected IsRunning() == true after StartCore")
	}

	// Restart semantics: a second StartCore must stop the running core
	// first and stay healthy.
	if err := StartCore(tmp, cfgPath, "127.0.0.1:0", "unit-test-secret", 0, 48); err != nil {
		t.Fatalf("restart StartCore failed: %v", err)
	}
	if !IsRunning() {
		t.Fatalf("expected IsRunning() == true after restart")
	}

	StopCore()
	if IsRunning() {
		t.Fatalf("expected IsRunning() == false after StopCore")
	}
	StopCore() // idempotent
}
