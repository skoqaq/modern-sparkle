package main

import (
	"context"
	"fmt"
	"go.yaml.in/yaml/v3"
	"net"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

type tapForwarder struct {
	cmd  *exec.Cmd
	done chan error
	args string
}

func (t *tapForwarder) stop() {
	if t.cmd == nil {
		return
	}
	select {
	case <-t.done:
	default:
		_ = t.cmd.Process.Kill()
		<-t.done
	}
	t.cmd = nil
}
func tapProfile(m map[string]any) bool {
	dns, _ := m["dns"].(map[string]any)
	t, _ := m["tun"].(map[string]any)
	host, port, err := net.SplitHostPort(scalar(dns, "listen"))
	return t["enable"] != true && dns["enable"] == true && err == nil && (host == "" || host == "0.0.0.0") && port == "53"
}

// CFW TAP profiles send packets from the named adapter into the local SOCKS listener.
func (a *App) reconcileTap(config []byte) error {
	if runtime.GOOS != "windows" {
		return nil
	}
	var m map[string]any
	if err := yaml.Unmarshal(config, &m); err != nil {
		return err
	}
	_, err := net.InterfaceByName("cfw-tap")
	if err != nil || !tapProfile(m) || number(m, "mixed-port", 0) == 0 {
		a.tap.stop()
		return nil
	}
	opts, _ := a.settings["tapOptions"].(map[string]any)
	option := func(k, fallback string) string {
		if v := scalar(opts, k); v != "" {
			return v
		}
		return fallback
	}
	ip := option("ip", "10.0.0.1")
	args := []string{"-tunName", "cfw-tap", "-tunDns", ip, "-tunAddr", ip, "-tunMask", option("subnet", "255.255.255.0"), "-tunGw", option("gateway", "10.0.0.0"), "-proxyServer", fmt.Sprintf("127.0.0.1:%d", number(m, "mixed-port", 0)), "-loglevel", "none"}
	key := strings.Join(args, " ")
	if a.tap.cmd != nil && a.tap.args == key {
		select {
		case <-a.tap.done:
			a.tap.cmd = nil
		default:
			return nil
		}
	}
	a.tap.stop()
	cmd := exec.Command(filepath.Join(filepath.Dir(a.bundled), "go-tun2socks.exe"), args...)
	quiet(cmd)
	cmd.Stdout = &a.engine.log
	cmd.Stderr = &a.engine.log
	if err := cmd.Start(); err != nil {
		return err
	}
	done := make(chan error, 1)
	a.tap = tapForwarder{cmd, done, key}
	go func() { done <- cmd.Wait() }()
	return nil
}

// Pick the physical outbound route before a TAP profile directs traffic to cfw-tap.
func selectTapInterface(config map[string]any) error {
	if runtime.GOOS != "windows" || !tapProfile(config) || scalar(config, "interface-name") != "" {
		return nil
	}
	if _, err := net.InterfaceByName("cfw-tap"); err != nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	shell := windowsShell()
	if shell == "" {
		return fmt.Errorf("Windows PowerShell is required to pick the TAP outbound interface")
	}
	cmd := exec.CommandContext(ctx, shell, "-NoProfile", "-NonInteractive", "-Command", `Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -PolicyStore ActiveStore | Where-Object InterfaceAlias -ne 'cfw-tap' | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1 -ExpandProperty InterfaceAlias`)
	quiet(cmd)
	b, err := cmd.Output()
	name := strings.TrimSpace(string(b))
	if err != nil || name == "" {
		return fmt.Errorf("select an outbound interface for the TAP profile")
	}
	config["interface-name"] = name
	return nil
}
