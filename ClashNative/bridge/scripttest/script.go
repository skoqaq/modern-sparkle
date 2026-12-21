// Package scripttest evaluates CFW Premium's Script Test locally with read-only Mihomo data.
package scripttest

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/oschwald/maxminddb-golang"
	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

type Input struct {
	Script                 string
	Metadata               map[string]any
	Endpoint, Secret, Home string
	RuleProviders          map[string]Provider
}
type Provider struct {
	Type, Behavior, Format, Path string
	Payload                      []string
}
type Result struct {
	Result string   `json:"result"`
	Logs   []string `json:"logs"`
}
type session struct {
	Input
	ctx    context.Context
	out    Result
	client *http.Client
}

func (s *session) get(route string, out any) error {
	host, port, e := net.SplitHostPort(s.Endpoint)
	ip, e2 := netip.ParseAddr(host)
	if e != nil || e2 != nil || !ip.IsLoopback() || port == "" {
		return errors.New("invalid local controller address")
	}
	req, e := http.NewRequestWithContext(s.ctx, http.MethodGet, "http://"+s.Endpoint+route, nil)
	if e != nil {
		return e
	}
	req.Header.Set("Authorization", "Bearer "+s.Secret)
	resp, e := s.client.Do(req)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("Mihomo returned %s", resp.Status)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 16<<20)).Decode(out)
}
func metadata(m map[string]any) *starlark.Dict {
	d := starlark.NewDict(len(m))
	str := func(key string) string {
		if v := m[key]; v != nil {
			return fmt.Sprint(v)
		}
		return ""
	}
	set := func(k, v string) { _ = d.SetKey(starlark.String(k), starlark.String(v)) }
	types := map[string]string{"2": "http", "3": "https", "4": "socks4", "5": "socks5", "6": "redir", "7": "tproxy", "8": "tun", "9": "tunnel"}
	kind := strings.ToLower(str("type"))
	if t, ok := types[kind]; ok {
		kind = t
	}
	set("type", kind)
	network := strings.ToLower(str("network"))
	if network == "0" {
		network = "tcp"
	} else if network == "1" {
		network = "udp"
	}
	set("network", network)
	for old, key := range map[string]string{"host": "host", "sourceIP": "src_ip", "destinationIP": "dst_ip", "sourcePort": "src_port", "destinationPort": "dst_port", "dnsMode": "dns_mode", "processPath": "process_path", "specialProxy": "special_proxy"} {
		set(key, str(old))
	}
	port, _ := strconv.Atoi(str("inboundPort"))
	_ = d.SetKey(starlark.String("inbound_port"), starlark.MakeInt(port))
	return d
}
func strField(d *starlark.Dict, k string) string {
	v, _, _ := d.Get(starlark.String(k))
	s, _ := starlark.AsString(v)
	return s
}
func single(name string, f func(string) (string, error)) *starlark.Builtin {
	return starlark.NewBuiltin(name, func(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kwargs []starlark.Tuple) (starlark.Value, error) {
		var value string
		if err := starlark.UnpackPositionalArgs(name, args, kwargs, 1, &value); err != nil {
			return nil, err
		}
		s, e := f(value)
		return starlark.String(s), e
	})
}
func (s *session) resolve(host string) (string, error) {
	if ip, e := netip.ParseAddr(host); e == nil {
		return ip.String(), nil
	}
	for _, t := range []string{"A", "AAAA"} {
		var resp struct {
			Answer []struct {
				Type int
				Data string
			}
		}
		if e := s.get("/dns/query?"+url.Values{"type": {t}, "name": {host}}.Encode(), &resp); e != nil {
			break
		}
		for _, a := range resp.Answer {
			if ip, e := netip.ParseAddr(a.Data); e == nil {
				return ip.String(), nil
			}
		}
	}
	return "", nil
}
func (s *session) geo(address string) (string, error) {
	ip := net.ParseIP(address)
	if ip == nil {
		return "", nil
	}
	if ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
		return "LAN", nil
	}
	for _, name := range []string{"Country.mmdb", "geoip.metadb", "geoip.mmdb"} {
		db, e := maxminddb.Open(filepath.Join(s.Home, name))
		if os.IsNotExist(e) {
			continue
		}
		if e != nil {
			return "", e
		}
		defer db.Close()
		var code string
		switch db.Metadata.DatabaseType {
		case "sing-geoip":
			e = db.Lookup(ip, &code)
		case "Meta-geoip0":
			var list []string
			e = db.Lookup(ip, &list)
			if len(list) > 0 {
				code = list[0]
			}
		default:
			var item struct {
				Country struct {
					ISO string `maxminddb:"iso_code"`
				} `maxminddb:"country"`
			}
			e = db.Lookup(ip, &item)
			code = item.Country.ISO
		}
		return strings.ToUpper(code), e
	}
	return "", errors.New("GeoIP database is unavailable in the core directory")
}
func (s *session) contextValue() starlark.Value {
	fn := starlark.StringDict{"resolve_ip": single("resolve_ip", s.resolve), "geoip": single("geoip", s.geo)}
	for _, name := range []string{"resolve_process_name", "resolve_process_path"} {
		fn[name] = starlark.NewBuiltin(name, func(_ *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
			var data *starlark.Dict
			if e := starlark.UnpackPositionalArgs(b.Name(), args, kw, 1, &data); e != nil {
				return nil, e
			}
			p := strField(data, "process_path")
			if p != "" && b.Name() == "resolve_process_name" {
				p = filepath.Base(strings.ReplaceAll(p, "\\", "/"))
			}
			return starlark.String(p), nil
		})
	}
	fn["log"] = starlark.NewBuiltin("log", func(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var msg string
		if e := starlark.UnpackPositionalArgs("log", args, kw, 1, &msg); e != nil {
			return nil, e
		}
		if len(s.out.Logs) < 256 {
			s.out.Logs = append(s.out.Logs, msg)
		}
		return starlark.None, nil
	})
	return &scriptContext{session: s, values: fn}
}

type scriptContext struct {
	session *session
	values  starlark.StringDict
}

func (*scriptContext) String() string        { return "ctx" }
func (*scriptContext) Type() string          { return "context" }
func (*scriptContext) Freeze()               {}
func (*scriptContext) Truth() starlark.Bool  { return true }
func (*scriptContext) Hash() (uint32, error) { return 0, errors.New("context is not hashable") }
func (c *scriptContext) AttrNames() []string {
	return []string{"resolve_ip", "geoip", "resolve_process_name", "resolve_process_path", "log", "proxy_providers", "rule_providers"}
}
func (c *scriptContext) Attr(name string) (starlark.Value, error) {
	if v, ok := c.values[name]; ok {
		return v, nil
	}
	d := starlark.NewDict(8)
	switch name {
	case "proxy_providers":
		var content struct {
			Providers map[string]struct {
				Proxies []struct {
					Name    string
					Alive   bool
					History []struct{ Delay int }
				}
			}
		}
		if e := c.session.get("/providers/proxies", &content); e != nil {
			return nil, e
		}
		for group, p := range content.Providers {
			var list []starlark.Value
			for _, n := range p.Proxies {
				delay := 0
				if len(n.History) > 0 {
					delay = n.History[len(n.History)-1].Delay
				}
				obj := starlark.NewDict(3)
				_ = obj.SetKey(starlark.String("name"), starlark.String(n.Name))
				_ = obj.SetKey(starlark.String("alive"), starlark.Bool(n.Alive))
				_ = obj.SetKey(starlark.String("delay"), starlark.MakeInt(delay))
				list = append(list, obj)
			}
			_ = d.SetKey(starlark.String(group), starlark.NewList(list))
		}
	case "rule_providers":
		for group, p := range c.session.RuleProviders {
			matcher := starlark.NewBuiltin("match", func(_ *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
				var data *starlark.Dict
				if e := starlark.UnpackPositionalArgs("match", args, kw, 1, &data); e != nil {
					return nil, e
				}
				ok, e := p.matches(c.session.Home, data)
				return starlark.Bool(ok), e
			})
			_ = d.SetKey(starlark.String(group), starlarkstruct.FromStringDict(starlark.String("provider"), starlark.StringDict{"match": matcher}))
		}
	default:
		return nil, nil
	}
	c.values[name] = d
	return d, nil
}
func Evaluate(ctx context.Context, in Input) (Result, error) {
	if len(in.Script) > 1<<20 {
		return Result{}, errors.New("script exceeds 1 MiB")
	}
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	s := session{Input: in, ctx: ctx, client: &http.Client{Transport: &http.Transport{DisableKeepAlives: true}, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }}}
	thread := &starlark.Thread{Name: "CFW Script Test", Print: func(_ *starlark.Thread, msg string) {
		if len(s.out.Logs) < 256 {
			s.out.Logs = append(s.out.Logs, msg)
		}
	}}
	thread.SetMaxExecutionSteps(1000000)
	stop := context.AfterFunc(ctx, func() { thread.Cancel("script test timed out") })
	defer stop()
	gl, e := starlark.ExecFile(thread, "script.star", in.Script, nil)
	if e != nil {
		return s.out, e
	}
	main, ok := gl["main"].(starlark.Callable)
	if !ok {
		return s.out, errors.New("define main(ctx, metadata)")
	}
	value, e := starlark.Call(thread, main, starlark.Tuple{s.contextValue(), metadata(in.Metadata)}, nil)
	if e != nil {
		if detail, ok := e.(*starlark.EvalError); ok {
			return s.out, errors.New(detail.Backtrace())
		}
		return s.out, e
	}
	policy, ok := starlark.AsString(value)
	if !ok || policy == "" {
		return s.out, errors.New("main must return a proxy policy name")
	}
	s.out.Result = policy
	return s.out, nil
}
