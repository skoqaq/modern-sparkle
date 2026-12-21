package scripttest

import (
	"errors"
	"fmt"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"strings"

	"go.starlark.net/starlark"
	"go.yaml.in/yaml/v3"
)

func domainMatch(pattern, host string) bool {
	pattern = strings.ToLower(strings.TrimSuffix(pattern, "."))
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if suffix, ok := strings.CutPrefix(pattern, "+."); ok {
		return host == suffix || strings.HasSuffix(host, "."+suffix)
	}
	if strings.HasPrefix(pattern, ".") {
		return strings.HasSuffix(host, pattern)
	}
	a, b := strings.Split(pattern, "."), strings.Split(host, ".")
	if len(a) != len(b) {
		return false
	}
	for i, v := range a {
		if v != "*" && v != b[i] {
			return false
		}
	}
	return true
}
func networkMatch(pattern, address string) bool {
	ip, e := netip.ParseAddr(address)
	if e != nil {
		return false
	}
	p, e := netip.ParsePrefix(pattern)
	if e == nil {
		return p.Contains(ip)
	}
	addr, e := netip.ParseAddr(pattern)
	return e == nil && addr == ip
}
func (p Provider) matches(home string, m *starlark.Dict) (bool, error) {
	values := p.Payload
	if p.Path != "" && p.Type != "inline" {
		file := p.Path
		if !filepath.IsAbs(file) {
			file = filepath.Join(home, file)
		}
		root, e := filepath.EvalSymlinks(home)
		if e != nil {
			return false, e
		}
		resolved, e := filepath.EvalSymlinks(file)
		if e != nil {
			return false, e
		}
		rel, e := filepath.Rel(root, resolved)
		if e != nil || !filepath.IsLocal(rel) {
			return false, errors.New("rule provider file is outside the core data directory")
		}
		f, e := os.Open(resolved)
		if e != nil {
			return false, e
		}
		defer f.Close()
		b, e := io.ReadAll(io.LimitReader(f, 8<<20+1))
		if e != nil {
			return false, e
		}
		if len(b) > 8<<20 {
			return false, errors.New("rule provider file exceeds 8 MiB")
		}
		switch strings.ToLower(p.Format) {
		case "", "yaml":
			var body struct{ Payload []string }
			if e = yaml.Unmarshal(b, &body); e != nil {
				return false, e
			}
			values = body.Payload
		case "text":
			values = strings.Split(string(b), "\n")
		default:
			return false, fmt.Errorf("cannot read %s rule provider in the local script tester", p.Format)
		}
	}
	host := strField(m, "host")
	for _, v := range values {
		v = strings.TrimSpace(v)
		if v == "" || strings.HasPrefix(v, "#") {
			continue
		}
		switch p.Behavior {
		case "domain":
			if domainMatch(v, host) {
				return true, nil
			}
		case "ipcidr":
			if networkMatch(v, strField(m, "dst_ip")) {
				return true, nil
			}
		case "classical":
			key, value, _ := strings.Cut(v, ",")
			value, _, _ = strings.Cut(value, ",")
			var match bool
			switch strings.ToUpper(key) {
			case "DOMAIN":
				match = strings.EqualFold(host, value)
			case "DOMAIN-SUFFIX":
				match = domainMatch("+."+value, host)
			case "DOMAIN-KEYWORD":
				match = strings.Contains(strings.ToLower(host), strings.ToLower(value))
			case "IP-CIDR", "IP-CIDR6":
				match = networkMatch(value, strField(m, "dst_ip"))
			case "SRC-IP-CIDR":
				match = networkMatch(value, strField(m, "src_ip"))
			case "DST-PORT":
				match = value == strField(m, "dst_port")
			case "SRC-PORT":
				match = value == strField(m, "src_port")
			case "NETWORK":
				match = strings.EqualFold(value, strField(m, "network"))
			case "PROCESS-PATH":
				match = strings.EqualFold(value, strField(m, "process_path"))
			case "PROCESS-NAME":
				match = strings.EqualFold(value, filepath.Base(strings.ReplaceAll(strField(m, "process_path"), "\\", "/")))
			case "MATCH":
				match = true
			default:
				return false, fmt.Errorf("unsupported classical rule %s", key)
			}
			if match {
				return true, nil
			}
		default:
			return false, errors.New("unknown rule provider behavior")
		}
	}
	return false, nil
}
