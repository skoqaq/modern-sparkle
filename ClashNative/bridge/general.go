package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"maps"
	"net"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/gofrs/flock"
)

type coreVersionCache struct {
	file    os.FileInfo
	version string
}

var metaBanner = regexp.MustCompile(`(?im)^Mihomo(?:\s+Meta)?\s+(\S+)`)

func (a *App) coreVersion() (map[string]any, bool) {
	var live map[string]any
	if a.engine.requestInto("GET", "/version", nil, &live) == nil && strings.TrimSpace(scalar(live, "version")) != "" {
		return live, true
	}
	info, err := os.Stat(a.engine.bin)
	if err != nil {
		return nil, false
	}
	cached := a.versionCache
	if cached.file == nil || !os.SameFile(info, cached.file) || info.Size() != cached.file.Size() || !info.ModTime().Equal(cached.file.ModTime()) {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, a.engine.bin, "-v")
		quiet(cmd)
		var version string
		if b, err := cmd.Output(); err == nil {
			if m := metaBanner.FindSubmatch(b); len(m) > 1 {
				version = string(m[1])
			}
		}
		a.versionCache = coreVersionCache{info, version}
	}
	return map[string]any{"version": a.versionCache.version}, false
}
func isDefaultNativeInstallDir(base, dir string) bool {
	if base == "" {
		return false
	}
	return strings.EqualFold(dir, filepath.Join(base, "ModernSparkle-Native", "native")) ||
		strings.EqualFold(dir, filepath.Join(base, "CFW Native", "native"))
}
func (a *App) firewallProgram() string {
	if runtime.GOOS == "windows" && a.engine.managed {
		base := os.Getenv("ProgramW6432")
		if base == "" {
			base = os.Getenv("ProgramFiles")
		}
		if base != "" && !isDefaultNativeInstallDir(base, filepath.Dir(a.bundled)) {
			return filepath.Join(base, "CFW Native Service", "mihomo.exe")
		}
	}
	return a.engine.bin
}
func sameFileDigest(aPath, bPath string) bool {
	ai, ae := os.Stat(aPath)
	bi, be := os.Stat(bPath)
	if ae != nil || be != nil {
		return false
	}
	if ai.Size() != bi.Size() {
		return false
	}
	ab, ae := os.ReadFile(aPath)
	bb, be := os.ReadFile(bPath)
	if ae != nil || be != nil {
		return false
	}
	return sha256.Sum256(ab) == sha256.Sum256(bb)
}
func (a *App) serviceNeedsUpdate() bool {
	if runtime.GOOS != "windows" || !a.engine.managed {
		return false
	}
	base := os.Getenv("ProgramW6432")
	if base == "" {
		base = os.Getenv("ProgramFiles")
	}
	if base == "" || isDefaultNativeInstallDir(base, filepath.Dir(a.bundled)) {
		return false
	}
	svcDir := filepath.Join(base, "CFW Native Service")
	return !sameFileDigest(a.bundled, filepath.Join(svcDir, "mihomo.exe")) ||
		!sameFileDigest(a.helper, filepath.Join(svcDir, "cfw-system.exe"))
}
func (a *App) dashboardURL() string {
	host, port, _ := net.SplitHostPort(a.engine.endpoint)
	return "https://clash.razord.top/#/?host=" + url.QueryEscape(host) + "&port=" + url.QueryEscape(port)
}

type interfaceAddress struct {
	Name, Family, Address, Mask, MAC string
	Prefix                           int
	Internal                         bool
}

func interfaceAddresses() ([]interfaceAddress, error) {
	list, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	out := []interfaceAddress{}
	for _, iface := range list {
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ip, network, err := net.ParseCIDR(addr.String())
			if err != nil {
				continue
			}
			bits, _ := network.Mask.Size()
			family := "IPv6"
			if ip.To4() != nil {
				family = "IPv4"
			}
			out = append(out, interfaceAddress{iface.Name, family, ip.String(), net.IP(network.Mask).String(), iface.HardwareAddr.String(), bits, ip.IsLoopback()})
		}
	}
	return out, nil
}
func tunEnabled(app map[string]any) bool {
	tun, _ := app["tun"].(map[string]any)
	return tun["enable"] == true
}
func tunOptions(app map[string]any) map[string]any {
	filters := []string{"+.stun.*.*", "+.stun.*.*.*", "+.stun.*.*.*.*", "+.stun.*.*.*.*.*", "*.n.n.srv.nintendo.net", "+.stun.playstation.net", "xbox.*.*.microsoft.com", "*.*.xboxlive.com"}
	if runtime.GOOS == "windows" {
		filters = append(filters, "*.msftncsi.com", "*.msftconnecttest.com", "WORKGROUP")
	}
	opts := map[string]any{"stack": "gvisor", "auto-detect-interface": true, "interface-name": "", "nameserver": []string{"114.114.114.114", "223.5.5.5", "8.8.8.8"}, "fallback": []string{}, "fake-ip-filter": filters, "dns-hijack": []string{"any:53"}, "auto-redirect": false, "auto-route": true}
	legacy, _ := app["tun"].(map[string]any)
	for _, k := range []string{"stack", "auto-detect-interface", "dns-hijack", "auto-route", "auto-redirect"} {
		if v, ok := legacy[k]; ok {
			opts[k] = v
		}
	}
	custom, _ := app["tunOptions"].(map[string]any)
	maps.Copy(opts, custom)
	return opts
}
func validateGeneralOptions(key string, value any) (any, error) {
	m, ok := value.(map[string]any)
	if !ok {
		return nil, errors.New("expected settings object")
	}
	if key == "tapOptions" {
		for _, k := range []string{"ip", "subnet", "gateway"} {
			if ip := net.ParseIP(scalar(m, k)); ip == nil || ip.To4() == nil {
				return nil, fmt.Errorf("invalid IPv4 %s", k)
			}
		}
		return map[string]any{"ip": m["ip"], "subnet": m["subnet"], "gateway": m["gateway"]}, nil
	}
	for k, v := range m {
		switch k {
		case "stack":
			if !slices.Contains([]string{"gvisor", "system", "mixed"}, scalar(m, k)) {
				return nil, errors.New("invalid TUN stack")
			}
		case "auto-detect-interface", "auto-route", "auto-redirect":
			if _, ok := v.(bool); !ok {
				return nil, fmt.Errorf("expected boolean for %s", k)
			}
		case "interface-name":
			if _, ok := v.(string); !ok {
				return nil, errors.New("invalid interface name")
			}
		case "dns-hijack", "nameserver", "fallback", "fake-ip-filter":
			list, ok := v.([]any)
			if !ok {
				return nil, fmt.Errorf("expected list for %s", k)
			}
			for _, x := range list {
				if s, ok := x.(string); !ok || strings.TrimSpace(s) == "" {
					return nil, fmt.Errorf("invalid entry in %s", k)
				}
			}
		default:
			return nil, fmt.Errorf("unknown TUN option %s", k)
		}
	}
	return m, nil
}

// applyTunOptions applies the unified TUN defaults (gvisor + fake-ip) without
// overwriting existing keys. Explicit `tun` / `tunOptions` settings keys win
// over profile values; existing profile dns keys are preserved.
func applyTunOptions(config, app map[string]any) {
	defaults := tunOptions(nil)
	tun, _ := config["tun"].(map[string]any)
	tun = maps.Clone(tun)
	if tun == nil {
		tun = map[string]any{}
	}
	for _, k := range []string{"stack", "auto-route", "auto-detect-interface", "dns-hijack"} {
		if _, ok := tun[k]; !ok {
			tun[k] = defaults[k]
		}
	}
	if runtime.GOOS == "linux" {
		if _, ok := tun["auto-redirect"]; !ok {
			tun["auto-redirect"] = defaults["auto-redirect"]
		}
	}
	legacy, _ := app["tun"].(map[string]any)
	for _, k := range []string{"stack", "auto-detect-interface", "dns-hijack", "auto-route", "auto-redirect"} {
		if v, ok := legacy[k]; ok {
			tun[k] = v
		}
	}
	custom, _ := app["tunOptions"].(map[string]any)
	for _, k := range []string{"stack", "auto-detect-interface", "dns-hijack", "auto-route", "auto-redirect"} {
		if v, ok := custom[k]; ok {
			tun[k] = v
		}
	}
	tun["enable"] = true
	config["tun"] = tun
	if auto, _ := tun["auto-detect-interface"].(bool); !auto {
		if iface := scalar(custom, "interface-name"); iface != "" {
			config["interface-name"] = iface
		}
	}
	dns, _ := config["dns"].(map[string]any)
	dns = maps.Clone(dns)
	if dns == nil {
		dns = map[string]any{}
	}
	if _, ok := dns["enable"]; !ok {
		dns["enable"] = true
	}
	if _, ok := dns["enhanced-mode"]; !ok {
		dns["enhanced-mode"] = "fake-ip"
	}
	// Explicit user DNS options from tunOptions still win.
	for _, k := range []string{"nameserver", "fallback", "fake-ip-filter"} {
		if v, ok := custom[k]; ok {
			dns[k] = v
		}
	}
	config["dns"] = dns
}

func hasActiveNetworkInterface() bool {
	ifaces, err := net.Interfaces()
	if err != nil {
		return true
	}
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok || ipNet.IP == nil || ipNet.IP.IsLoopback() || ipNet.IP.IsLinkLocalUnicast() {
				continue
			}
			return true
		}
	}
	return false
}

// Mitigate Mihomo #3603: if TUN starts before any active interface exists at boot,
// auto-detect-interface can latch "<invalid>"; softly reload once an interface comes up.
func (a *App) watchBootInterface() <-chan struct{} {
	if !tunEnabled(a.settings) || hasActiveNetworkInterface() {
		return nil
	}
	writeLog(a.root, "gui", "TUN started with no active outbound interface; watching for network readiness")
	ready := make(chan struct{}, 1)
	go func() {
		for i := 0; i < 60; i++ {
			time.Sleep(2 * time.Second)
			if hasActiveNetworkInterface() {
				ready <- struct{}{}
				return
			}
		}
	}()
	return ready
}

// Run on the RPC loop so a delayed boot reload cannot race a profile or secret change.
func (a *App) reloadBootInterface() {
	if !tunEnabled(a.settings) {
		return
	}
	raw, err := os.ReadFile(filepath.Join(a.root, "runtime.yaml"))
	if err == nil {
		_, err = a.engine.request("PUT", "/configs?force=true", map[string]string{"payload": string(raw)})
	}
	if err != nil {
		writeLog(a.root, "gui", "Boot TUN reload failed: "+err.Error())
		return
	}
	_, _ = a.engine.request("POST", "/cache/fakeip/flush", nil)
	writeLog(a.root, "gui", "Network interface became ready; refreshed TUN configuration")
}

// os.Root.RemoveAll removes links themselves, including linked CFW subscription folders.
func removeUserData(dir string) error {
	if filepath.Base(dir) != "CFW Native" {
		return errors.New("unexpected data directory")
	}
	parent, err := os.OpenRoot(filepath.Dir(dir))
	if err != nil {
		return err
	}
	defer parent.Close()
	info, err := parent.Lstat("CFW Native")
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if info.IsDir() && info.Mode()&os.ModeSymlink == 0 {
		gate := flock.New(filepath.Join(dir, "instance.lock"))
		ok, err := gate.TryLock()
		if err != nil {
			return err
		}
		if !ok {
			return errors.New("CFW Native is still running")
		}
		if err = gate.Unlock(); err != nil {
			return err
		}
	}
	return parent.RemoveAll("CFW Native")
}

func (a *App) repairCore() error {
	fresh, err := os.ReadFile(filepath.Join(filepath.Dir(a.bundled), "Country.mmdb"))
	if err != nil {
		return err
	}
	return a.replaceDatabase(fresh)
}

func (a *App) replaceDatabase(fresh []byte) error {
	database := filepath.Join(a.root, "Country.mmdb")
	previous, err := previousFile(database)
	if err != nil {
		return err
	}
	if err = a.engine.stop(); err != nil {
		return err
	}
	if err = atomicFile(database, fresh); err == nil {
		if err = a.apply(a.catalog.Index); err == nil {
			return nil
		}
		err = errors.Join(err, restoreChanges([]fileChange{{path: database, before: previous}}))
	}
	if restart := a.apply(a.catalog.Index); restart != nil {
		a.startupError = restart.Error()
		return errors.Join(err, restart)
	}
	return err
}
