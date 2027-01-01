package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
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
	"strings"
	"time"

	"github.com/dop251/goja"
	"go.yaml.in/yaml/v3"
)

var scriptReservedCIDRs = func() []*net.IPNet {
	cidrs := []string{
		"0.0.0.0/8",
		"10.0.0.0/8",
		"100.64.0.0/10",
		"127.0.0.0/8",
		"169.254.0.0/16",
		"172.16.0.0/12",
		"192.0.2.0/24",
		"192.168.0.0/16",
		"198.18.0.0/15",
		"198.51.100.0/24",
		"203.0.113.0/24",
		"224.0.0.0/4",
		"240.0.0.0/4",
		"::/128",
		"::1/128",
		"fc00::/7",
		"fe80::/10",
		"ff00::/8",
	}
	nets := make([]*net.IPNet, 0, len(cidrs))
	for _, c := range cidrs {
		_, n, err := net.ParseCIDR(c)
		if err == nil {
			nets = append(nets, n)
		}
	}
	return nets
}()

func isBlockedScriptIP(ip net.IP) bool {
	if ip == nil {
		return true
	}
	if v4 := ip.To4(); v4 != nil {
		ip = v4
	}
	if ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || ip.IsUnspecified() || ip.IsMulticast() {
		return true
	}
	for _, n := range scriptReservedCIDRs {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

func validateScriptURL(address string) (*url.URL, error) {
	parsed, e := url.Parse(address)
	if e != nil || parsed.Host == "" || (parsed.Scheme != "https" && parsed.Scheme != "http") {
		return nil, errors.New("invalid request URL")
	}
	host := strings.ToLower(strings.TrimSuffix(parsed.Hostname(), "."))
	if host == "" || host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return nil, errors.New("loopback requests are blocked in scripts")
	}
	if ip := net.ParseIP(host); ip != nil && isBlockedScriptIP(ip) {
		return nil, errors.New("private, loopback, or reserved IP requests are blocked in scripts")
	}
	return parsed, nil
}

func safeSubscriptionDialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	dialer := &net.Dialer{Timeout: 15 * time.Second, KeepAlive: 30 * time.Second}
	if ip := net.ParseIP(host); ip != nil {
		if !ip.IsLoopback() && isBlockedScriptIP(ip) {
			return nil, errors.New("subscription target resolves to a blocked private address")
		}
		return dialer.DialContext(ctx, network, addr)
	}
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return nil, err
	}
	if len(ips) == 0 {
		return nil, errors.New("subscription host resolved to no IP addresses")
	}
	for _, ipAddr := range ips {
		if isBlockedScriptIP(ipAddr.IP) {
			return nil, errors.New("subscription target resolves to a blocked private address")
		}
	}
	return dialer.DialContext(ctx, network, net.JoinHostPort(ips[0].IP.String(), port))
}

func newSubscriptionTransport() *http.Transport {
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.DialContext = safeSubscriptionDialContext
	return tr
}

func newScriptHTTPClient() *http.Client {
	dialer := &net.Dialer{Timeout: 5 * time.Second, KeepAlive: 0}
	transport := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(addr)
			if err != nil {
				return nil, err
			}
			ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
			if err != nil {
				return nil, err
			}
			if len(ips) == 0 {
				return nil, errors.New("host resolved to no IP addresses")
			}
			for _, ipAddr := range ips {
				if isBlockedScriptIP(ipAddr.IP) {
					return nil, errors.New("private, loopback, or reserved IP requests are blocked in scripts")
				}
			}
			return dialer.DialContext(ctx, network, net.JoinHostPort(ips[0].IP.String(), port))
		},
		TLSHandshakeTimeout: 5 * time.Second,
	}
	return &http.Client{
		Transport: transport,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("stopped after 10 redirects")
			}
			if _, err := validateScriptURL(req.URL.String()); err != nil {
				return err
			}
			return nil
		},
	}
}

func yamlResult(v any) ([]byte, error) {
	if s, ok := v.(string); ok {
		return []byte(s), nil
	}
	if v == nil {
		return nil, errors.New("script returned no configuration")
	}
	return yaml.Marshal(v)
}
func script(root, logName, code, function string, arg any, extra ...any) (any, error) {
	vm := goja.New()
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	timer := time.AfterFunc(8*time.Second, func() { vm.Interrupt("script timed out") })
	defer timer.Stop()
	exports := vm.NewObject()
	module := vm.NewObject()
	module.Set("exports", exports)
	vm.Set("module", module)
	vm.Set("exports", exports)
	log := func(call goja.FunctionCall) goja.Value {
		values := make([]any, len(call.Arguments))
		for i, arg := range call.Arguments {
			values[i] = arg.String()
		}
		writeLog(root, logName, fmt.Sprintln(values...))
		return goja.Undefined()
	}
	console := map[string]any{"log": log, "info": log, "warn": log, "error": log}
	client := newScriptHTTPClient()
	helpers := map[string]any{"homeDir": root, "console": console, "notify": log,
		"yaml": map[string]any{"parse": func(s string) (any, error) { var v any; e := yaml.Unmarshal([]byte(s), &v); return v, e },
			"stringify": func(v any) (string, error) { b, e := yaml.Marshal(v); return string(b), e }},
		"axios": map[string]any{"get": func(address string) (map[string]any, error) {
			if _, e := validateScriptURL(address); e != nil {
				return nil, e
			}
			request, e := http.NewRequestWithContext(ctx, "GET", address, nil)
			if e != nil {
				return nil, e
			}
			res, e := client.Do(request)
			if e != nil {
				return nil, e
			}
			defer res.Body.Close()
			if res.StatusCode/100 != 2 {
				return nil, fmt.Errorf("HTTP %s", res.Status)
			}
			b, e := io.ReadAll(io.LimitReader(res.Body, 8<<20+1))
			if e != nil {
				return nil, e
			}
			if len(b) > 8<<20 {
				return nil, errors.New("script response exceeds 8 MiB")
			}
			var data any = string(b)
			if strings.Contains(res.Header.Get("Content-Type"), "json") {
				_ = json.Unmarshal(b, &data)
			}
			return map[string]any{"data": data, "status": res.StatusCode, "headers": res.Header}, nil
		}},
	}
	vm.Set("console", console)
	_, err := vm.RunString(code)
	if err != nil {
		return nil, err
	}
	fn, ok := goja.AssertFunction(module.Get("exports").ToObject(vm).Get(function))
	if !ok {
		return nil, fmt.Errorf("export module.exports.%s", function)
	}
	args := []goja.Value{vm.ToValue(arg), vm.ToValue(helpers)}
	for _, x := range extra {
		args = append(args, vm.ToValue(x))
	}
	out, err := fn(goja.Undefined(), args...)
	if err != nil {
		return nil, err
	}
	if p, ok := out.Export().(*goja.Promise); ok {
		if p.State() == goja.PromiseStateRejected {
			return nil, errors.New(p.Result().String())
		}
		if p.State() != goja.PromiseStateFulfilled {
			return nil, errors.New("script is waiting for an unavailable event source")
		}
		out = p.Result()
	}
	return out.Export(), nil
}
func localFile(root, name string) ([]byte, error) {
	if !filepath.IsAbs(name) {
		name = filepath.Join(root, name)
	}
	return os.ReadFile(name)
}
func scriptSource(root string, spec map[string]any) (string, error) {
	if s := scalar(spec, "code"); s != "" {
		return s, nil
	}
	if f := scalar(spec, "file"); f != "" {
		b, e := localFile(root, f)
		return string(b), e
	}
	return "", errors.New("configure a script with code or file")
}
func (a *App) runTray() (string, error) {
	path := scalar(a.settings, "trayScriptPath")
	if path == "" {
		return "", errors.New("Choose a tray script first")
	}
	b, e := localFile(a.root, path)
	if e != nil {
		return "", e
	}
	v, e := script(a.root, "tray", string(b), "run", nil)
	if v == nil {
		return "", e
	}
	return fmt.Sprint(v), e
}
func (a *App) runAction(q Args) (any, error) {
	m, e := decodeMapping([]byte(scalar(a.settings, "scriptsText")))
	if e != nil {
		return nil, e
	}
	specs, _ := m["scripts"].(map[string]any)
	spec, _ := specs[q.Key].(map[string]any)
	code, e := scriptSource(a.root, spec)
	if e != nil {
		return nil, e
	}
	var data any
	switch q.Key {
	case "profile":
		i, e := findProfile(a.catalog, q.ID)
		if e != nil {
			return nil, e
		}
		b, _ := json.Marshal(a.catalog.Files[i])
		_ = json.Unmarshal(b, &data)
	case "proxy":
		data, e = a.engine.request("GET", "/proxies/"+url.PathEscape(q.Name), nil)
		if e != nil {
			return nil, e
		}
	default:
		return nil, errors.New("invalid action")
	}
	v, e := script(a.root, "actions", code, "run", data)
	if e != nil {
		writeLog(a.root, "actions", e.Error())
	}
	return v, e
}

type downloadOptions struct{ root, headers, unsafe, parsers string }

func (a *App) downloadSettings() downloadOptions {
	return downloadOptions{a.root, scalar(a.settings, "headersText"), scalar(a.settings, "unsafeURLsText"), scalar(a.settings, "profileParsersText")}
}

type subscriptionTransport struct {
	allowed  map[string]bool
	insecure *http.Transport
	fallback http.RoundTripper
}

func (t subscriptionTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if t.allowed[r.URL.String()] {
		return t.insecure.RoundTrip(r)
	}
	if t.fallback != nil {
		return t.fallback.RoundTrip(r)
	}
	return http.DefaultTransport.RoundTrip(r)
}
func (o downloadOptions) configure(client *http.Client, req *http.Request, address string) error {
	if o.headers != "" {
		var d struct{ Headers map[string]string }
		if e := yaml.Unmarshal([]byte(o.headers), &d); e != nil {
			return e
		}
		for k, v := range d.Headers {
			req.Header.Set(k, v)
		}
	}
	if o.unsafe != "" {
		var d struct {
			URLs []string `yaml:"urls"`
		}
		if e := yaml.Unmarshal([]byte(o.unsafe), &d); e != nil {
			return e
		}
		if len(d.URLs) > 0 {
			allowed := map[string]bool{}
			for _, v := range d.URLs {
				allowed[v] = true
			}
			var transport *http.Transport
			if tr, ok := client.Transport.(*http.Transport); ok && tr != nil {
				transport = tr.Clone()
			} else {
				transport = newSubscriptionTransport()
			}
			transport.DisableKeepAlives = true
			transport.TLSClientConfig = &tls.Config{InsecureSkipVerify: true}
			client.Transport = subscriptionTransport{allowed: allowed, insecure: transport}
		}
	}
	return nil
}
func (o downloadOptions) parse(p Profile, b []byte) ([]byte, error) {
	var config struct{ Parsers []map[string]any }
	if e := yaml.Unmarshal([]byte(o.parsers), &config); e != nil {
		return nil, e
	}
	for _, rule := range config.Parsers {
		exact, pattern := scalar(rule, "url"), scalar(rule, "reg")
		if exact != "" {
			if exact != p.URL {
				continue
			}
		} else if pattern != "" {
			rx, e := regexp.Compile(pattern)
			if e != nil {
				return nil, e
			}
			if !rx.MatchString(p.URL) {
				continue
			}
		} else {
			continue
		}
		var result any
		var e error
		inline := rule["yaml"]
		code := scalar(rule, "code")
		file := scalar(rule, "file")
		if file != "" && code == "" && inline == nil {
			data, err := localFile(o.root, file)
			if err != nil {
				return nil, err
			}
			if strings.HasSuffix(strings.ToLower(file), ".js") {
				code = string(data)
			} else {
				e = yaml.Unmarshal(data, &inline)
			}
		}
		if e == nil && code != "" {
			result, e = script(o.root, "parsers", code, "parse", string(b), map[string]any{"url": p.URL, "name": p.Name})
			if e == nil {
				b, e = yamlResult(result)
			}
		} else if e == nil && inline != nil {
			var patches map[string]any
			if s, ok := inline.(string); ok {
				patches, e = decodeMapping([]byte(s))
			} else {
				patches, _ = inline.(map[string]any)
			}
			if e == nil {
				b, e = patchProfile(b, patches)
			}
		}
		if e != nil {
			writeLog(o.root, "parsers", e.Error())
			return nil, e
		}
	}
	return b, nil
}
func patchProfile(b []byte, patch map[string]any) ([]byte, error) {
	if patch == nil {
		return nil, errors.New("invalid parser YAML")
	}
	m, e := decodeMapping(b)
	if e != nil {
		return nil, e
	}
	for _, k := range []string{"rules", "proxies", "proxy-groups"} {
		pre, _ := patch["prepend-"+k].([]any)
		post, _ := patch["append-"+k].([]any)
		if len(pre)+len(post) > 0 {
			old, _ := m[k].([]any)
			m[k] = append(append(append([]any{}, pre...), old...), post...)
		}
	}
	for _, k := range []string{"proxy-providers", "rule-providers"} {
		if v, ok := patch["mix-"+k].(map[string]any); ok {
			old, _ := m[k].(map[string]any)
			if old == nil {
				old = map[string]any{}
			}
			mergeMap(old, v)
			m[k] = old
		}
	}
	if cmds, ok := patch["commands"].([]any); ok && len(cmds) > 0 {
		if err := parserCommands(m, cmds); err != nil {
			return nil, err
		}
	}
	if obj, ok := patch["mix-object"].(map[string]any); ok {
		for k, v := range obj {
			m[k] = v
		}
	}
	return yaml.Marshal(m)
}

type childDefinition struct {
	Command string
	Args    []string
	Options struct {
		Cwd string
		Env map[string]string
	}
	Log bool
}

func childDefinitions(v string) ([]childDefinition, error) {
	var all struct{ Processes []childDefinition }
	if err := yaml.Unmarshal([]byte(v), &all); err != nil {
		return nil, err
	}
	for _, d := range all.Processes {
		if strings.TrimSpace(d.Command) == "" {
			return nil, errors.New("missing child process command")
		}
	}
	return all.Processes, nil
}
func (a *App) startChildren() error {
	defs, e := childDefinitions(scalar(a.settings, "childProcessText"))
	if e != nil {
		return e
	}
	for _, d := range defs {
		cmd := exec.Command(d.Command, d.Args...)
		quiet(cmd)
		cmd.Dir = d.Options.Cwd
		cmd.Env = os.Environ()
		for k, v := range d.Options.Env {
			cmd.Env = append(cmd.Env, k+"="+v)
		}
		var opened []*os.File
		if d.Log && cmd.Dir != "" {
			for _, which := range []string{"out", "err"} {
				f, e := os.OpenFile(filepath.Join(cmd.Dir, "cfw-child-process-"+which+".log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
				if e != nil {
					for _, x := range opened {
						x.Close()
					}
					return e
				}
				opened = append(opened, f)
			}
			cmd.Stdout = opened[0]
			cmd.Stderr = opened[1]
		}
		err := cmd.Start()
		for _, f := range opened {
			f.Close()
		}
		if err != nil {
			return err
		}
		a.children = append(a.children, cmd)
		go cmd.Wait()
	}
	return nil
}
func (a *App) stopChildren() {
	for _, cmd := range a.children {
		_ = cmd.Process.Kill()
	}
}
func (a *App) providerFile(method string, q Args) (any, error) {
	var data map[string]any
	if a.catalog.Index >= 0 {
		var e error
		data, e = readMapping(filepath.Join(a.profiles, a.catalog.Files[a.catalog.Index].Time))
		if e != nil {
			return nil, e
		}
	}
	providers, _ := data["proxy-providers"].(map[string]any)
	p, _ := providers[q.Name].(map[string]any)
	path := scalar(p, "path")
	if path == "" {
		return nil, errors.New("This provider has no local file")
	}
	if !filepath.IsAbs(path) {
		path = filepath.Join(a.root, path)
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return nil, err
	}
	root, err := filepath.EvalSymlinks(a.root)
	if err != nil {
		return nil, err
	}
	rel, err := filepath.Rel(root, resolved)
	if err != nil || !filepath.IsLocal(rel) {
		return nil, errors.New("provider file is outside the core data directory")
	}
	if method == "provider-read" {
		b, e := os.ReadFile(resolved)
		return string(b), e
	}
	b := []byte(q.Text)
	m, e := decodeMapping(b)
	if e != nil {
		return nil, e
	}
	if _, ok := m["proxies"].([]any); !ok {
		return nil, errors.New("expected a provider proxies list")
	}
	old, e := os.ReadFile(resolved)
	if e != nil {
		return nil, e
	}
	if bytes.Equal(old, b) {
		return nil, nil
	}
	if e = atomicFile(resolved, b); e == nil {
		e = a.apply(a.catalog.Index)
		if e != nil {
			_ = atomicFile(resolved, old)
			_ = a.apply(a.catalog.Index)
		}
	}
	return nil, e
}
