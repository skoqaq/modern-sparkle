package main

import (
	"cfw-native/bridge/scripttest"
	"context"
	"go.yaml.in/yaml/v3"

	"bufio"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"github.com/getsentry/sentry-go"
	"github.com/gofrs/flock"
	"io"
	"log"
	"maps"
	"net"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"syscall"

	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"time"
)

type App struct {
	geoProgress                     func(int)
	tap                             tapForwarder
	subconv                         subconverterManager
	versionCache                    coreVersionCache
	connections                     connectionSnapshot
	children                        []*exec.Cmd
	pac                             *pacServer
	detach                          bool
	root, profiles, helper, bundled string
	legacy                          string
	catalog                         Catalog
	catalogBase                     Catalog
	catalogStamp                    uint64
	settings                        map[string]any
	engine                          Engine
	startupError                    string
}

func appDirs() (string, string) {
	home, _ := os.UserHomeDir()
	base, _ := os.UserConfigDir()
	return filepath.Join(base, "CFW Native"), filepath.Join(home, ".config", "clash")
}
func openApp(root, legacy, core, helper string) (*App, error) {
	abs, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	a := &App{root: abs, profiles: filepath.Join(abs, "profiles"), helper: helper, bundled: core, legacy: legacy}
	if err = os.MkdirAll(abs, 0700); err != nil {
		return nil, err
	}
	local := filepath.Join(abs, "settings.yaml")
	a.settings, err = readMapping(local)
	if os.IsNotExist(err) {
		a.settings = map[string]any{"language": "en", "mixed-port": 7890, "mode": "rule", "log-level": "info", "allow-lan": false, "ipv6": true}
		if cfg, e := readMapping(filepath.Join(legacy, "config.yaml")); e == nil {
			for _, k := range []string{"mixed-port", "allow-lan", "ipv6", "mode", "log-level"} {
				if v, ok := cfg[k]; ok {
					a.settings[k] = v
				}
			}
		}
		err = saveYAML(local, a.settings)
	}
	if err != nil {
		return nil, err
	}
	applyDefaults(a.settings, false)
	if scalar(a.settings, "coreSecret") == "" {
		a.settings["coreSecret"] = newSecret()
	}
	if a.settings["randomMixedPort"] == true {
		endpoint, e := availablePort()
		if e != nil {
			return nil, e
		}
		_, port, _ := net.SplitHostPort(endpoint)
		a.settings["mixed-port"], _ = strconv.Atoi(port)
	}
	if err = a.persistSettings(); err != nil {
		return nil, err
	}
	writeLog(a.root, "gui", "Starting CFW Native 2027.01.002")
	a.catalog, err = readCatalog(a.profiles)
	if os.IsNotExist(err) {
		dir, de := legacyProfilesDir(legacy)
		if de != nil {
			return nil, de
		}
		if _, de = os.Stat(filepath.Join(dir, "list.yml")); de == nil {
			// First launch: share the CFW 0.20.21 catalog by linking it in place;
			// fall back to a copy when linking is not possible.
			if linkErr := linkLegacyProfiles(a.profiles, dir); linkErr == nil {
				writeLog(a.root, "gui", "Linked subscription profiles to "+dir)
				a.catalog, err = readCatalog(a.profiles)
			} else {
				log.Printf("link legacy profiles failed (%v); importing a copy", linkErr)
				writeLog(a.root, "gui", fmt.Sprintf("Linked profiles unavailable (%v); imported a copy", linkErr))
				a.catalog, err = importLegacy(legacy, a.profiles)
			}
		} else if os.IsNotExist(de) {
			err = os.MkdirAll(a.profiles, 0700)
			if err == nil {
				err = saveYAML(filepath.Join(a.profiles, "list.yml"), a.catalog)
			}
		} else {
			err = de
		}
	}
	if err != nil {
		return nil, err
	}
	a.resetCatalogBaseline()
	a.engine = Engine{bin: core, home: abs, service: a.system, managed: a.settings["serviceMode"] == true}
	a.engine.unexpectedExit = func() {
		if _, err := os.Stat(filepath.Join(a.root, "proxy-before.json")); err == nil {
			_, _ = a.system("proxy-off", "")
			writeLog(a.root, "gui", "Local core exited; system proxy restored")
		}
	}
	if tag, ok := a.settings["activeCore"].(string); ok && (tag == "bundled" || validFilename(tag)) {
		if path := a.corePath(tag); path != core {
			if _, er := os.Stat(path); er == nil {
				a.engine.bin = path
			}
		}
	}
	if err = a.engine.setup(a.settings); err != nil {
		return nil, err
	}
	for _, file := range []string{"Country.mmdb", "geoip.metadb", "GeoSite.dat", "GeoIP.dat"} {
		dest := filepath.Join(abs, file)
		if _, er := os.Stat(dest); os.IsNotExist(er) {
			for _, dir := range []string{legacy, filepath.Dir(core)} {
				if b, er := os.ReadFile(filepath.Join(dir, file)); er == nil {
					if er = atomicFile(dest, b); er != nil {
						return nil, er
					}
					break
				}
			}
		}
	}
	if a.engine.managed {
		if err = a.engine.stop(); err != nil {
			_, _ = a.engine.log.Write([]byte("SERVICE_STOP_ERR: " + err.Error() + "\n"))
		}
	}
	if err = a.apply(a.catalog.Index); err != nil {
		a.startupError = err.Error()
	}
	if err := a.startChildren(); err != nil {
		writeLog(a.root, "gui", err.Error())
	}
	return a, nil
}
func (a *App) apply(index int) error {
	return a.loadIndex(index, nil, nil)
}

// If previous is supplied, commit list.yml only after the new runtime and TAP
// are ready. The caller restores the in-memory catalog on failure.
func (a *App) loadIndex(index int, m map[string]any, previous *Catalog) error {
	var current Profile
	if index >= 0 {
		current = a.catalog.Files[index]
		if m == nil {
			var err error
			m, err = readMapping(filepath.Join(a.profiles, current.Time))
			if err != nil {
				return err
			}
		}
	}
	b, err := a.engine.render(m, a.settings, current)
	if err != nil {
		return err
	}
	// Fixed ports fail closed; randomMixedPort picks a fresh port and retries.
	attempts := 1
	if a.settings["randomMixedPort"] == true {
		attempts = controllerPortAttempts
	}
	var backup runtimeBackup
	for attempt := 1; ; attempt++ {
		backup, err = a.engine.apply(b)
		if err == nil {
			break
		}
		if attempts > 1 && attempt < attempts && isMixedPortConflict(err) {
			endpoint, availErr := availablePort()
			if availErr != nil {
				return availErr
			}
			_, portStr, _ := net.SplitHostPort(endpoint)
			port, convErr := strconv.Atoi(portStr)
			if convErr != nil {
				return err
			}
			next, patchErr := setYAMLMixedPort(b, port)
			if patchErr != nil {
				return patchErr
			}
			b = next
			a.settings["mixed-port"] = port
			if persistErr := a.persistSettings(); persistErr != nil {
				return persistErr
			}
			continue
		}
		return err
	}
	if err = a.reconcileTap(b); err == nil && previous != nil {
		err = a.save()
	}
	if err != nil {
		if rollback := a.engine.restore(backup); rollback != nil {
			return errors.Join(err, rollback)
		}
		if !backup.running {
			a.tap.stop()
			return err
		}
		if previous == nil {
			previous = &a.catalog
		}
		if previous.Index >= 0 {
			a.engine.restoreChoices(previous.Files[previous.Index])
		}
		return errors.Join(err, a.reconcileTap(backup.body))
	}
	a.startupError = ""
	if index >= 0 {
		a.engine.restoreChoices(current)
	}
	return nil
}

// save writes list.yml, rebasing onto concurrent edits from another product
// that shares the linked profiles directory instead of overwriting them.
func (a *App) save() error {
	path := filepath.Join(a.profiles, "list.yml")
	merged := a.catalog
	if diskBytes, err := os.ReadFile(path); err == nil {
		if catalogDigest(diskBytes) != a.catalogStamp {
			disk, err := readCatalog(a.profiles)
			if err != nil {
				return fmt.Errorf("catalog changed on disk: %w", err)
			}
			merged = threeWayMergeCatalog(a.catalogBase, disk, a.catalog)
		}
	}
	b, err := yaml.Marshal(merged)
	if err != nil {
		return err
	}
	if err = atomicFile(path, b); err != nil {
		return err
	}
	a.catalog = merged
	a.catalogBase = cloneCatalog(merged)
	a.catalogStamp = catalogDigest(b)
	return nil
}
func (a *App) disconnectAll() {
	if _, err := a.engine.request("DELETE", "/connections", nil); err != nil {
		writeLog(a.root, "gui", "disconnect connections: "+err.Error())
	}
}
func (a *App) selectAt(i int) error {
	old := a.catalog
	a.catalog.Index = i
	if err := a.loadIndex(i, nil, &old); err != nil {
		a.catalog = old
		return err
	}
	if old.Index != i && a.settings["connProfile"] == true {
		a.disconnectAll()
	}
	return nil
}

type Args struct {
	Offset, Limit                                 int
	Reverse, Frozen                               bool
	ID, Name, URL, Path, Text, Key, Group, Choice string
	Passphrase, Recipient, Identity               string
	Value                                         any
	Order                                         []string
}

// A malformed core payload must not take the whole bridge down with it.
func (a *App) safeDispatch(method string, q Args) (v any, e error) {
	defer func() {
		if r := recover(); r != nil {
			sentry.CaptureMessage(fmt.Sprintf("rpc %s panicked: %v", method, r))
			v, e = nil, fmt.Errorf("%s failed: %v", method, r)
		}
	}()
	return a.dispatch(method, q)
}

func (a *App) dispatch(method string, q Args) (any, error) {
	switch method {
	case "preferences-schema":
		return json.RawMessage(preferenceJSON), nil
	case "reset-preferences":
		return nil, a.resetPreferences()
	case "renew-secret":
		return nil, a.renewSecret()
	case "clear-fakeip":
		return a.engine.request("POST", "/cache/fakeip/flush", nil)
	case "clear-dns":
		return a.engine.request("POST", "/cache/dns/flush", nil)
	case "subconverter-status":
		return a.subconverterStatus(), nil
	case "subconverter-start":
		info, err := a.startSubconverter()
		if err != nil {
			return nil, err
		}
		if q.Key == "open" {
			if u, ok := info["url"].(string); ok && u != "" {
				_, _ = a.system("open-url", u)
			}
		}
		return info, nil
	case "subconverter-stop":
		a.stopSubconverter()
		return map[string]any{"running": false}, nil
	case "profiles-convert-download":
		return a.profilesConvertDownload(q)
	case "parser-log":
		return readLog(a.root, "parsers")
	case "actions-log":
		return readLog(a.root, "actions")
	case "tray-run":
		return a.runTray()
	case "run-action":
		return a.runAction(q)
	case "refresh-rule-provider":
		return a.engine.request("PUT", "/providers/rules/"+url.PathEscape(q.Name), nil)
	case "providers":
		return a.engine.request("GET", "/providers/proxies", nil)
	case "provider-read", "provider-write":
		return a.providerFile(method, q)
	case "detach-service":
		if !a.engine.managed || a.settings["lightweightMode"] != true {
			return nil, errors.New("Lightweight mode requires Service Mode")
		}
		if a.settings["systemProxyType"] == "PAC" {
			return nil, errors.New("Keep the dashboard in the tray while it is serving PAC")
		}
		a.detach = true
		return true, nil
	case "profile-info", "profile-settings", "profile-copy", "profile-reveal", "profile-external", "profile-home", "profile-qr", "profile-parsers", "profile-diff", "profile-section", "profile-add-rule", "profile-model", "profile-model-save":
		return a.profileAction(method, q)
	case "profile-times":
		times := make(map[string]int64, len(a.catalog.Files))
		for _, profile := range a.catalog.Files {
			times[profile.Time] = 0
			if info, err := os.Stat(filepath.Join(a.profiles, profile.Time)); err == nil {
				times[profile.Time] = info.ModTime().Unix()
			}
		}
		return times, nil
	case "update-geo":
		return a.engine.request("POST", "/upgrade/geo", nil)
	case "dashboard":
		return a.system("open-url", a.dashboardURL())
	case "mixin-docs":
		return a.system("open-url", "https://docs.cfw.lbyczf.com/contents/mixin.html")
	case "script-docs":
		return a.system("open-url", "https://github.com/Dreamacro/clash/wiki/Clash-Premium-Features#script")
	case "open-logs":
		return a.system("open-folder", filepath.Join(a.root, "logs"))
	case "open-downloads":
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, err
		}
		return a.system("open-folder", filepath.Join(home, "Downloads"))
	case "network-interfaces":
		return interfaceAddresses()
	case "script-test":
		data, ok := q.Value.(map[string]any)
		if !ok {
			return nil, errors.New("invalid test metadata")
		}
		if err := a.setPreference("testScriptContent", q.Text); err != nil {
			return nil, err
		}
		var cfg struct {
			Providers map[string]scripttest.Provider `yaml:"rule-providers"`
		}
		if b, e := os.ReadFile(filepath.Join(a.root, "runtime.yaml")); e == nil {
			if e = yaml.Unmarshal(b, &cfg); e != nil {
				return nil, e
			}
		}
		return scripttest.Evaluate(context.Background(), scripttest.Input{Script: q.Text, Metadata: data, Endpoint: a.engine.endpoint, Secret: a.engine.secret, Home: a.root, RuleProviders: cfg.Providers})
	case "dns-query":
		host := strings.TrimSpace(q.Name)
		if host == "" {
			return nil, errors.New("enter a host")
		}
		return a.engine.request("GET", "/dns/query?"+url.Values{"name": {host}, "type": {strings.ToUpper(q.Key)}}.Encode(), nil)
	case "preview-config":
		b, err := os.ReadFile(filepath.Join(a.root, "runtime.yaml"))
		return string(b), err
	case "repair-core":
		return nil, a.repairCore()
	case "reconcile-tap":
		return nil, a.apply(a.catalog.Index)
	case "general-options":
		if q.Key == "defaults" {
			return tunOptions(nil), nil
		}
		return tunOptions(a.settings), nil
	case "geo-options":
		return map[string]any{"url": a.settings["geoURL"], "license": a.settings["geoLicense"]}, nil
	case "update-mmdb":
		var notify func(int)
		if q.Choice == "progress" {
			notify = a.geoProgress
		}
		return nil, a.updateMMDB(q.URL, q.Text, notify)
	case "state":
		var geoModified int64
		if info, err := os.Stat(filepath.Join(a.root, "Country.mmdb")); err == nil {
			geoModified = info.ModTime().Unix()
		}
		v, connected := a.coreVersion()
		public := maps.Clone(a.settings)
		delete(public, "coreSecret")
		delete(public, "geoLicense")
		if connected {
			var live map[string]any
			if a.engine.requestInto("GET", "/configs", nil, &live) == nil {
				for _, key := range []string{"mixed-port", "allow-lan", "ipv6", "log-level"} {
					if v, ok := live[key]; ok {
						public[key] = v
					}
				}
			}
		}
		linked, legacyProfiles, linkPrompt := a.profilesLinkInfo()
		var legacyValue any
		if legacyProfiles != "" {
			legacyValue = legacyProfiles
		}
		return map[string]any{"catalog": a.catalog, "home": a.root, "profiles": resolvedCatalog(a.profiles), "profilesLinked": linked, "legacyProfiles": legacyValue, "profilesLinkPrompt": linkPrompt, "settings": public, "version": v, "controller": a.engine.endpoint, "corePath": a.firewallProgram(), "geoModified": geoModified, "newClient": newerInstaller(), "connected": connected, "serviceNeedUpdate": a.serviceNeedsUpdate(), "subconverter": a.subconverterStatus(), "error": a.startupError}, nil
	case "service-status":
		if !a.engine.managed {
			return false, nil
		}
		status, err := a.system("service-status", "")
		if err != nil || status != "true" {
			return false, err
		}
		_, err = a.engine.request("GET", "/version", nil)
		return err == nil, nil
	case "service-mode":
		if q.Key == "update" {
			if runtime.GOOS == "windows" && a.engine.bin != a.bundled {
				return nil, errors.New("Restore the bundled signed core before updating the Windows service")
			}
			if err := a.engine.stop(); err != nil {
				return nil, err
			}
			_, _ = a.system("service-remove", "")
			if _, err := a.system("service-install", ""); err != nil {
				return nil, err
			}
			a.engine.managed = true
			a.settings["serviceMode"] = true
			if err := a.apply(a.catalog.Index); err != nil {
				return nil, err
			}
			return nil, saveYAML(filepath.Join(a.root, "settings.yaml"), a.settings)
		}
		enabled, ok := q.Value.(bool)
		if !ok {
			return nil, errors.New("expected service mode switch")
		}
		if enabled && runtime.GOOS == "windows" && a.engine.bin != a.bundled {
			return nil, errors.New("Restore the bundled signed core before starting the Windows service")
		}
		if enabled {
			if _, err := a.system("service-install", ""); err != nil {
				return nil, err
			}
		}
		old := a.engine.managed
		oldLightweight := a.settings["lightweightMode"]
		if err := a.engine.stop(); err != nil {
			return nil, err
		}
		a.engine.managed = enabled
		a.settings["serviceMode"] = enabled
		if !enabled {
			// Lightweight mode requires Service Mode; clear it together.
			a.settings["lightweightMode"] = false
		}
		err := a.apply(a.catalog.Index)
		if err == nil {
			err = saveYAML(filepath.Join(a.root, "settings.yaml"), a.settings)
		}
		if err != nil {
			a.engine.stop()
			a.engine.managed = old
			a.settings["serviceMode"] = old
			a.settings["lightweightMode"] = oldLightweight
			a.apply(a.catalog.Index)
			return nil, err
		}
		if !enabled {
			_, err = a.system("service-remove", "")
		}
		return nil, err
	case "check-core":
		tag, _, err := officialAsset()
		return tag, err
	case "update-core":
		return a.updateCore()
	case "rollback-core":
		tag, _ := a.settings["previousCore"].(string)
		return tag, a.activate(tag)
	case "import-folder", "link-folder":
		return nil, a.importFolder(q.Path, method == "link-folder")
	case "link-default-profiles":
		res, err := a.linkDefaultProfiles()
		return res, err
	case "dismiss-profiles-link":
		return nil, a.dismissProfilesLink()
	case "backup-export":
		p, err := a.exportBackupWithOptions(backupExportOptions{
			Passphrase: q.Passphrase,
			Recipient:  q.Recipient,
		})
		if err != nil {
			return nil, err
		}
		return map[string]any{"path": p}, nil
	case "backup-import":
		return nil, a.importBackupWithOptions(q.Path, backupImportOptions{
			Passphrase: q.Passphrase,
			Identity:   q.Identity,
		})
	case "validate":
		cfg, err := a.engine.render(nil, a.settings)
		if a.catalog.Index >= 0 {
			m, e := readMapping(filepath.Join(a.profiles, a.catalog.Files[a.catalog.Index].Time))
			if e != nil {
				return nil, e
			}
			cfg, err = a.engine.render(m, a.settings, a.catalog.Files[a.catalog.Index])
		}
		if err != nil {
			return nil, err
		}
		return nil, a.engine.validate(cfg)
	case "restart":
		if err := a.engine.stop(); err != nil {
			return nil, err
		}
		err := a.apply(a.catalog.Index)
		if err != nil {
			a.startupError = err.Error()
		}
		return nil, err
	case "logs":
		if a.engine.managed {
			if runtime.GOOS == "windows" {
				// SEC-09: the service writes under the SYSTEM-only ProgramData
				// tree; a read-only ACE for Users lets the GUI read it directly.
				base := os.Getenv("ProgramData")
				if base == "" {
					base = `C:\ProgramData`
				}
				f, e := os.Open(filepath.Join(base, "ModernSparkle", "ClashNative", "Service", "Logs", "service.log"))
				if e != nil {
					return []string{"service log unavailable: " + e.Error()}, nil
				}
				defer f.Close()
				info, e := f.Stat()
				if e != nil {
					return nil, e
				}
				if info.Size() > 65536 {
					if _, e = f.Seek(-65536, io.SeekEnd); e != nil {
						return nil, e
					}
				}
				b, e := io.ReadAll(io.LimitReader(f, 65536))
				return []string{string(b)}, e
			}
			log, e := a.system("service-logs", "")
			return []string{log}, e
		}
		return a.engine.log.read(), nil
	case "traffic-totals":
		var totals struct {
			Upload   int64 `json:"uploadTotal"`
			Download int64 `json:"downloadTotal"`
		}
		err := a.engine.requestInto("GET", "/connections", nil, &totals)
		return totals, err
	case "connection-list":
		return a.connectionsView(q)
	case "proxies", "connections", "configs", "rules":
		return a.engine.request("GET", "/"+method, nil)
	case "close":
		path := "/connections"
		if q.ID != "" {
			path += "/" + url.PathEscape(q.ID)
		}
		return a.engine.request("DELETE", path, nil)
	case "group-delay":
		return a.engine.request("GET", "/group/"+url.PathEscape(q.Name)+"/delay?timeout="+strconv.Itoa(number(a.settings, "latencyTimeout", 5000))+"&url="+url.QueryEscape(scalar(a.settings, "latencyUrl")), nil)
	case "delay":
		return a.engine.request("GET", "/proxies/"+url.PathEscape(q.Name)+"/delay?timeout="+strconv.Itoa(number(a.settings, "latencyTimeout", 5000))+"&url="+url.QueryEscape(scalar(a.settings, "latencyUrl")), nil)
	case "choice":
		if _, err := a.engine.request("PUT", "/proxies/"+url.PathEscape(q.Group), map[string]string{"name": q.Choice}); err != nil {
			return nil, err
		}
		if err := a.breakProxyConnections(q.Group); err != nil {
			writeLog(a.root, "gui", "disconnect proxy connections: "+err.Error())
		}
		if a.catalog.Index < 0 {
			return nil, nil
		}
		p := &a.catalog.Files[a.catalog.Index]
		previous := p.More
		p.More = maps.Clone(previous)
		if p.More == nil {
			p.More = map[string]any{}
		}
		old, _ := p.More["selected"].([]any)
		out := []any{}
		for _, item := range old {
			m, _ := item.(map[string]any)
			if m["name"] != q.Group {
				out = append(out, item)
			}
		}
		p.More["selected"] = append(out, map[string]any{"name": q.Group, "now": q.Choice})
		if err := a.save(); err != nil {
			p.More = previous
			return nil, err
		}
		return nil, nil
	case "select":
		i, err := findProfile(a.catalog, q.ID)
		if err != nil {
			return nil, err
		}
		return nil, a.selectAt(i)
	case "import", "download", "refresh", "edit":
		return a.writeProfile(method, q)
	case "read", "rename", "delete":
		i, err := findProfile(a.catalog, q.ID)
		if err != nil {
			return nil, err
		}
		p := a.catalog.Files[i]
		if method == "read" {
			path := filepath.Join(a.profiles, p.Time)
			if p.URL != "" {
				if edit, e := previousFile(companion(path, ".change")); e != nil {
					return nil, e
				} else if edit != nil {
					return string(edit), nil
				}
			}
			b, e := os.ReadFile(path)
			return string(b), e
		}
		if method == "rename" {
			if strings.TrimSpace(q.Name) == "" {
				return nil, errors.New("empty name")
			}
			a.catalog.Files[i].Name = q.Name
			err = a.save()
			if err != nil {
				a.catalog.Files[i].Name = p.Name
			}
			return nil, err
		}
		return nil, a.deleteProfile(i)
	case "reorder":
		if len(q.Order) != len(a.catalog.Files) {
			return nil, errors.New("list changed")
		}
		var selected string
		if a.catalog.Index >= 0 {
			selected = a.catalog.Files[a.catalog.Index].Time
		}
		seen := map[string]bool{}
		items := []Profile{}
		for _, id := range q.Order {
			i, e := findProfile(a.catalog, id)
			if e != nil || seen[id] {
				return nil, errors.New("invalid profile order")
			}
			seen[id] = true
			items = append(items, a.catalog.Files[i])
		}
		old := a.catalog
		a.catalog.Files = items
		a.catalog.Index, _ = findProfile(a.catalog, selected)
		err := a.save()
		if err != nil {
			a.catalog = old
		}
		return nil, err
	case "setting":
		return nil, a.setPreference(q.Key, q.Value)
	case "proxy-on", "proxy-off", "proxy-status":
		return a.systemProxy(method)
	case "open-folder":
		arg := a.root
		if q.Key == "profiles" {
			arg = resolvedCatalog(a.profiles)
		}
		if q.Key == "logs" {
			arg = filepath.Join(a.root, "logs")
			if err := os.MkdirAll(arg, 0700); err != nil {
				return nil, err
			}
		}
		return a.system(method, arg)
	}
	return nil, fmt.Errorf("unknown method %q", method)
}
func (a *App) writeProfile(method string, q Args) (any, error) {
	i := -1
	var err error
	p := Profile{Time: fmt.Sprintf("%d.yml", time.Now().UnixNano()), URL: q.URL, Name: q.Name}
	if method == "refresh" || method == "edit" {
		i, err = findProfile(a.catalog, q.ID)
		if err != nil {
			return nil, err
		}
		p = a.catalog.Files[i]
	} else if method == "download" {
		for n, x := range a.catalog.Files {
			if x.URL == q.URL {
				i = n
				p = x
				break
			}
		}
	}
	var b []byte
	switch method {
	case "edit":
		b = []byte(q.Text)
	case "import":
		b, err = os.ReadFile(q.Path)
		p.Name = filepath.Base(q.Path)
	default:
		p, b, err = fetchProfile(p, a.downloadSettings())
	}
	if err != nil {
		return nil, err
	}
	return a.commitProfile(method, i, p, b)
}
func (a *App) commitProfile(method string, i int, p Profile, b []byte) (any, error) {
	m, err := decodeMapping(b)
	if err != nil {
		return nil, err
	}
	old := a.catalog
	old.Files = append([]Profile{}, old.Files...)
	file := filepath.Join(a.profiles, p.Time)
	var prev []byte
	if i >= 0 {
		prev, err = os.ReadFile(file)
		if err != nil {
			return nil, err
		}
	} else if _, err := os.Lstat(file); !os.IsNotExist(err) {
		if err != nil {
			return nil, err
		}
		return nil, errors.New("new profile filename already exists")
	}
	var changes []fileChange
	if i >= 0 && p.URL != "" {
		b, changes, err = subscriptionChanges(method, file, prev, b)
		if err != nil {
			return nil, err
		}
		m, err = decodeMapping(b)
		if err != nil {
			return nil, err
		}
	}
	changes = append(changes, fileChange{file, prev, b})
	if err = commitChanges(changes); err != nil {
		return nil, err
	}
	if i < 0 {
		i = len(a.catalog.Files)
		a.catalog.Files = append(a.catalog.Files, p)
	} else {
		a.catalog.Files[i] = p
	}
	if a.catalog.Index < 0 || ((method == "download" || method == "refresh") && a.settings["selectAfterUpdated"] == true) {
		a.catalog.Index = i
	}
	if a.catalog.Index == i {
		err = a.loadIndex(i, m, &old)
	} else {
		err = a.save()
	}
	if err != nil {
		a.catalog = old
		return nil, errors.Join(err, restoreChanges(changes))
	}
	if old.Index != a.catalog.Index && old.Index >= 0 && a.settings["connProfile"] == true {
		a.disconnectAll()
	}
	if err == nil && (method == "download" || method == "refresh") && a.settings["showNotifications"] == true {
		title := "Profile updated"
		if a.settings["language"] == "zh-CN" {
			title = "配置已更新"
		}
		cmd := exec.Command(a.helper, "notify", title, p.Name)
		quiet(cmd)
		if cmd.Start() == nil {
			go cmd.Wait()
		}
	}
	return p, err
}
func main() {
	flushSentry := initSentry()
	defer flushSentry()
	defer func() {
		// sentry.Recover() would swallow the panic and exit 0, hiding the crash from the UI.
		if r := recover(); r != nil {
			sentry.CaptureMessage(fmt.Sprintf("bridge panic: %v", r))
			fmt.Fprintf(os.Stderr, "bridge panic: %v\n%s\n", r, debug.Stack())
			flushSentry()
			os.Exit(3)
		}
	}()
	root, legacy := appDirs()
	bin, _ := os.Executable()
	suffix := ""
	if runtime.GOOS == "windows" {
		suffix = ".exe"
	}
	home := flag.String("home", root, "native data directory")
	old := flag.String("legacy", legacy, "original CFW data directory")
	core := flag.String("core", filepath.Join(filepath.Dir(bin), "mihomo"+suffix), "Mihomo executable")
	helper := flag.String("system", filepath.Join(filepath.Dir(bin), "cfw-system"+suffix), "Rust system helper")
	purge := flag.Bool("remove-user-data", false, "remove this user's CFW Native data")
	flag.Parse()
	if *purge {
		// The uninstall prompt and the helper must agree on this user's exact folder.
		if flag.NArg() != 1 || !strings.EqualFold(filepath.Clean(flag.Arg(0)), filepath.Clean(root)) {
			fmt.Fprintln(os.Stderr, "Uninstall data path does not match the current profile")
			os.Exit(1)
		}
		if err := removeUserData(root); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if err := os.MkdirAll(*home, 0700); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	lock := flock.New(filepath.Join(*home, "instance.lock"))
	if held, err := lock.TryLock(); err != nil || !held {
		fmt.Fprintln(os.Stderr, "CFW Native data directory is already in use", err)
		os.Exit(1)
	}
	defer lock.Unlock()
	a, err := openApp(*home, *old, *core, *helper)
	if err != nil {
		sentry.CaptureException(err)
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	defer func() {
		a.stopSubconverter()
		a.tap.stop()
		a.stopChildren()
		if !a.detach {
			_, _ = a.systemProxy("proxy-off")
			_ = a.engine.stop()
		}
		a.stopPAC()
		writeLog(a.root, "gui", "Dashboard closed")
	}()
	scan := bufio.NewScanner(os.Stdin)
	scan.Buffer(make([]byte, 65536), 40<<20)
	enc := json.NewEncoder(os.Stdout)
	a.geoProgress = func(percent int) { _ = enc.Encode(map[string]any{"event": "geo-progress", "value": percent}) }
	input := make(chan []byte)
	go func() {
		defer close(input)
		for scan.Scan() {
			input <- append([]byte(nil), scan.Bytes()...)
		}
	}()
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	sig := make(chan os.Signal, 2)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(sig)
	networkReady := a.watchBootInterface()
	attempts := map[string]time.Time{}
	results := make(chan subscriptionResult, 8)
	for {
		var line []byte
		select {
		case <-sig:
			return
		case <-networkReady:
			networkReady = nil
			a.reloadBootInterface()
			continue
		case now := <-tick.C:
			a.scheduleRefresh(now, attempts, results)
			continue
		case result := <-results:
			a.finishRefresh(result, attempts, time.Now())
			continue
		case b, open := <-input:
			if !open {
				return
			}
			line = b
		}
		var req struct {
			ID     int    `json:"id"`
			Method string `json:"method"`
			Args   Args   `json:"args"`
		}
		if err = json.Unmarshal(line, &req); err != nil {
			enc.Encode(map[string]any{"id": 0, "error": err.Error()})
			continue
		}
		if req.Method == "quit" {
			enc.Encode(map[string]any{"id": req.ID, "result": true})
			break
		}
		tx := sentry.StartTransaction(context.Background(), "rpc."+req.Method)
		v, e := a.safeDispatch(req.Method, req.Args)
		tx.Finish()
		reply := map[string]any{"id": req.ID, "result": v}
		if e != nil {
			reply["error"] = scrubSentryString(e.Error())
			writeLog(a.root, "gui", req.Method+" failed: "+scrubSentryString(e.Error()))
		}
		if enc.Encode(reply) != nil {
			break
		}
	}
}
