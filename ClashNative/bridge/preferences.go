package main

import (
	"crypto/rand"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/dop251/goja"
)

//go:embed preferences.json
var preferenceJSON []byte

type preference struct {
	Key, En, Zh, Type, Platform, When, Unless string
	Default                                   any
	Options                                   []string
	Min, Max                                  int
}
type section struct {
	En, Zh, Platform string
	Items            []preference
}

var catalogue []section
var preferences map[string]preference

func init() {
	if err := json.Unmarshal(preferenceJSON, &catalogue); err != nil {
		panic(err)
	}
	preferences = map[string]preference{}
	for _, group := range catalogue {
		for _, item := range group.Items {
			if item.Platform == "" {
				item.Platform = group.Platform
			}
			preferences[item.Key] = item
		}
	}
}

// platformMatches gates schema items: "desktop" marks the CMFA-style items
// that every desktop target shows (the Flutter side hides them on Android
// the same way); anything else must match the host GOOS exactly.
func platformMatches(itemPlatform, goos string) bool {
	switch itemPlatform {
	case "":
		return true
	case "desktop":
		return goos == "windows" || goos == "linux"
	default:
		return itemPlatform == goos
	}
}
func applyDefaults(settings map[string]any, reset bool) {
	for key, p := range preferences {
		if p.Type == "action" || !platformMatches(p.Platform, runtime.GOOS) {
			continue
		}
		if _, ok := settings[key]; !ok || reset {
			v := p.Default
			if n, ok := v.(float64); ok {
				v = int(n)
			}
			settings[key] = v
		}
	}
}
func (a *App) persistSettings() error {
	return saveYAML(filepath.Join(a.root, "settings.yaml"), a.settings)
}
func scalar(settings map[string]any, key string) string { s, _ := settings[key].(string); return s }
func number(settings map[string]any, key string, fallback int) int {
	switch n := settings[key].(type) {
	case int:
		return n
	case float64:
		return int(n)
	}
	return fallback
}
func validatePreference(key string, value any) (any, error) {
	p, ok := preferences[key]
	if !ok {
		switch key {
		case "mixed-port":
			p = preference{Type: "number", Min: 0, Max: 65535}
		case "mode":
			p = preference{Type: "choice", Options: []string{"global", "rule", "direct"}}
		case "language":
			p = preference{Type: "choice", Options: []string{"en", "zh-CN"}}
		case "log-level":
			p = preference{Type: "choice", Options: []string{"silent", "error", "warning", "info", "debug"}}
		case "allow-lan", "ipv6", "autoLaunch", "mixinEnabled", "connectionReverse", "minimizeToTray":
			p.Type = "switch"
		case "proxyCommand", "testScriptContent", "connectionOrder", "menuOrder":
			p.Type = "text"
		case "tapOptions", "tunOptions":
			return validateGeneralOptions(key, value)
		case "tun":
			m, ok := value.(map[string]any)
			if _, good := m["enable"].(bool); !ok || !good {
				return nil, errors.New("invalid TUN configuration")
			}
			return m, nil
		default:
			return nil, fmt.Errorf("unknown setting %q", key)
		}
	}
	if !platformMatches(p.Platform, runtime.GOOS) || p.Type == "action" {
		return nil, errors.New("unavailable setting")
	}
	invalid := fmt.Errorf("invalid value for %s", key)
	switch p.Type {
	case "switch":
		if _, ok := value.(bool); !ok {
			return nil, invalid
		}
	case "number":
		n, err := strconv.Atoi(fmt.Sprint(value))
		if err != nil || n < p.Min || n > p.Max {
			return nil, invalid
		}
		return n, nil
	case "choice":
		v, ok := value.(string)
		if !ok || !slices.Contains(p.Options, v) {
			return nil, invalid
		}
	default:
		v, ok := value.(string)
		if !ok || len(v) > 2<<20 {
			return nil, invalid
		}
		switch key {
		case "mixinJsText", "pacContentText":
			if _, err := goja.Compile(key, v, false); err != nil {
				return nil, err
			}
		case "latencyUrl":
			u, err := url.Parse(v)
			if err != nil || u.Host == "" || (u.Scheme != "https" && u.Scheme != "http") {
				return nil, invalid
			}
		case "trayColorForeground":
			if len(v) != 7 || v[0] != '#' {
				return nil, invalid
			}
			if _, e := strconv.ParseUint(v[1:], 16, 24); e != nil {
				return nil, invalid
			}
		case "staticSystemProxyHost":
			if v != "" && (len(v) > 253 || strings.ContainsAny(v, "/;= \r\n\t")) {
				return nil, invalid
			}
		case "iconDefault", "iconSystemProxy", "trayScriptPath":
			if v != "" {
				if !filepath.IsAbs(v) {
					return nil, invalid
				}
				f, e := os.Stat(v)
				if e != nil {
					return nil, e
				}
				if f.IsDir() {
					return nil, invalid
				}
			}
		case "trayOrders":
			for _, token := range strings.FieldsFunc(v, func(r rune) bool { return r == ',' || r == ' ' }) {
				if !slices.Contains([]string{"icon", "text", "speed"}, token) {
					return nil, invalid
				}
			}
		default:
			if p.Type == "document" {
				m, e := decodeMapping([]byte(v))
				if e != nil {
					return nil, e
				}
				required := map[string]string{"unsafeURLsText": "urls", "bypassText": "bypass", "childProcessText": "processes", "profileParsersText": "parsers", "headersText": "headers", "scriptsText": "scripts"}[key]
				if required != "" {
					switch required {
					case "scripts", "headers":
						if _, ok := m[required].(map[string]any); !ok {
							return nil, fmt.Errorf("expected mapping %q", required)
						}
					default:
						if _, ok := m[required].([]any); !ok {
							return nil, fmt.Errorf("expected list %q", required)
						}
					}
				}
				if key == "childProcessText" {
					if _, e := childDefinitions(v); e != nil {
						return nil, e
					}
				}
			}
		}
	}
	return value, nil
}
func (a *App) setPreference(key string, value any) error {
	value, err := validatePreference(key, value)
	if err != nil {
		return err
	}
	if key == "lightweightMode" && value == true && !a.engine.managed {
		return errors.New("Lightweight mode requires Service Mode")
	}
	if key == "hideTrayIcon" && value == true && a.settings["hideAfterStartup"] == true ||
		key == "hideAfterStartup" && value == true && a.settings["hideTrayIcon"] == true {
		return errors.New("A visible tray icon is required to reopen the dashboard")
	}
	old := a.settings
	a.settings = maps.Clone(old)
	a.settings[key] = value
	if key == "connectionOrder" {
		order := value.(string)
		prior, _ := old["connectionOrder"].(string)
		if prior == "" {
			prior = "Time"
		}
		tags, _ := old["connectionReverseByOrder"].(map[string]any)
		next := map[string]any{}
		maps.Copy(next, tags)
		reversed, _ := old["connectionReverse"].(bool)
		next[prior] = reversed
		if prior == order {
			next[order] = !reversed
		}
		a.settings["connectionReverseByOrder"] = next
		a.settings["connectionReverse"] = next[order] == true
	}
	core := key == "tunOptions" && tunEnabled(a.settings) || slices.Contains([]string{"mixed-port", "allow-lan", "mode", "log-level", "ipv6", "tun", "mixinEnabled", "interfaceName"}, key) ||
		(strings.HasPrefix(key, "mixin") && a.settings["mixinEnabled"] == true)
	proxyChange := key == "mixed-port" || runtime.GOOS == "windows" && slices.Contains([]string{"systemProxyType", "staticSystemProxyHost", "specifyHttpProxyProtocol", "bypassText", "pacContentText"}, key)
	active := false
	if proxyChange {
		_, statErr := os.Stat(filepath.Join(a.root, "proxy-before.json"))
		if statErr == nil {
			active, err = a.proxyOwned()
		}
	}
	if err == nil && core {
		err = a.apply(a.catalog.Index)
	}
	if err == nil && key == "autoLaunch" {
		err = a.autoStart(value == true)
	}
	if err == nil && active {
		_, err = a.systemProxy("proxy-on")
	}
	if err == nil {
		err = a.persistSettings()
	}
	if err != nil {
		a.settings = old
		if core {
			a.apply(a.catalog.Index)
		}
		if key == "autoLaunch" {
			a.autoStart(old[key] == true)
		}
		if active {
			_, _ = a.systemProxy("proxy-on")
		}
		return err
	}
	if key == "mode" && old[key] != value && a.settings["connMode"] == true {
		a.disconnectAll()
	}
	return err
}
func (a *App) autoStart(on bool) error {
	exe := filepath.Join(filepath.Dir(filepath.Dir(a.bundled)), "ModernSparkle-Native")
	if runtime.GOOS == "windows" {
		exe += ".exe"
	}
	verb := "autostart-off"
	if on {
		verb = "autostart-on"
	}
	_, err := a.system(verb, exe)
	return err
}
func (a *App) resetPreferences() error {
	old := a.settings
	a.settings = maps.Clone(old)
	applyDefaults(a.settings, true)
	wasOn := false
	if _, e := os.Stat(filepath.Join(a.root, "proxy-before.json")); e == nil {
		var err error
		wasOn, err = a.proxyOwned()
		if err != nil {
			a.settings = old
			return err
		}
	}
	err := a.apply(a.catalog.Index)
	if err == nil && wasOn {
		_, err = a.systemProxy("proxy-on")
	}
	if err == nil {
		err = a.persistSettings()
	}
	if err != nil {
		a.settings = old
		a.apply(a.catalog.Index)
		if wasOn {
			_, _ = a.systemProxy("proxy-on")
		}
	}
	return err
}
func availablePort() (string, error) {
	l, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		return "", e
	}
	defer l.Close()
	return l.Addr().String(), nil
}
func newSecret() string {
	var token [16]byte
	rand.Read(token[:])
	token[6] = token[6]&0x0f | 0x40
	token[8] = token[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", token[:4], token[4:6], token[6:8], token[8:10], token[10:])
}
func (a *App) renewSecret() error {
	old := a.engine.secret
	if err := a.engine.stop(); err != nil {
		return err
	}
	a.engine.secret = newSecret()
	a.settings["coreSecret"] = a.engine.secret
	err := a.apply(a.catalog.Index)
	if err == nil {
		err = a.persistSettings()
	}
	if err != nil {
		a.engine.stop()
		a.engine.secret = old
		a.settings["coreSecret"] = old
		a.apply(a.catalog.Index)
	}
	return err
}
func (a *App) breakProxyConnections(group string) error {
	switch a.settings["connProxy"] {
	case "all":
		_, err := a.engine.request("DELETE", "/connections", nil)
		return err
	case "chain":
		var list struct {
			Connections []struct {
				ID     string
				Chains []string
			}
		}
		if err := a.engine.requestInto("GET", "/connections", nil, &list); err != nil {
			return err
		}
		for _, c := range list.Connections {
			if slices.Contains(c.Chains, group) {
				if _, err := a.engine.request("DELETE", "/connections/"+url.PathEscape(c.ID), nil); err != nil {
					return err
				}
			}
		}
	}
	return nil
}
func writeLog(root, name, line string) {
	dir := filepath.Join(root, "logs")
	if os.MkdirAll(dir, 0700) != nil {
		return
	}
	path := filepath.Join(dir, name+".log")
	if f, e := os.Stat(path); e == nil && f.Size() > 2<<20 {
		_ = os.Rename(path, path+".old")
	}
	f, e := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if e != nil {
		return
	}
	defer f.Close()
	fmt.Fprintln(f, time.Now().Format(time.RFC3339), line)
}
func readLog(root, name string) (string, error) {
	b, e := os.ReadFile(filepath.Join(root, "logs", name+".log"))
	if os.IsNotExist(e) {
		return "", nil
	}
	return string(b), e
}

var installerName = regexp.MustCompile(`(?i)^CFW\.Native\.(?:Setup\.)?(\d{4})\.(\d{1,2})(?:\.(\d+))?\.(windows-x64\.exe|linux-amd64\.deb)$`)

func newerInstaller() any {
	home, e := os.UserHomeDir()
	if e != nil {
		return nil
	}
	files, e := os.ReadDir(filepath.Join(home, "Downloads"))
	if e != nil {
		return nil
	}
	best := [3]int{2026, 12, 0}
	name := ""
	for _, entry := range files {
		if entry.IsDir() {
			continue
		}
		m := installerName.FindStringSubmatch(entry.Name())
		if m == nil || !strings.HasPrefix(strings.ToLower(m[4]), runtime.GOOS) {
			continue
		}
		var version [3]int
		for i := range version {
			version[i], _ = strconv.Atoi(m[i+1])
		}
		if slices.Compare(version[:], best[:]) > 0 {
			best = version
			name = entry.Name()
		}
	}
	if name == "" {
		return nil
	}
	return name
}
