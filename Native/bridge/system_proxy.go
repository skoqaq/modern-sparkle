package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"go.yaml.in/yaml/v3"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"time"
)

type pacServer struct {
	http    *http.Server
	address string
	content atomic.Value
}

func (a *App) stopPAC() {
	if a.pac != nil {
		_ = a.pac.http.Close()
		a.pac = nil
	}
}
func (a *App) ensurePAC() (string, error) {
	source := scalar(a.settings, "pacContentText")
	if !strings.Contains(source, "FindProxyForURL") {
		return "", errors.New("PAC must define FindProxyForURL")
	}
	source = strings.ReplaceAll(source, "%mixed-port%", fmt.Sprint(a.settings["mixed-port"]))
	if a.pac == nil {
		listener, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return "", err
		}
		p := &pacServer{address: "http://" + listener.Addr().String() + "/proxy.pac"}
		p.content.Store(source)
		p.http = &http.Server{ReadHeaderTimeout: 3 * time.Second, WriteTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != "GET" || r.URL.Path != "/proxy.pac" {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
			w.Header().Set("Cache-Control", "no-store")
			fmt.Fprint(w, p.content.Load())
		})}
		a.pac = p
		go p.http.Serve(listener)
	} else {
		a.pac.content.Store(source)
	}
	return a.pac.address, nil
}
func (a *App) proxyOwned() (bool, error) { s, e := a.system("proxy-owned", ""); return s == "true", e }
func (a *App) systemProxy(method string) (string, error) {
	if method == "proxy-off" {
		if _, e := os.Stat(filepath.Join(a.root, "proxy-before.json")); os.IsNotExist(e) {
			a.stopPAC()
			return "", nil
		}
		s, e := a.system(method, "")
		if e == nil {
			a.stopPAC()
		}
		return s, e
	}
	if method == "proxy-on" && number(a.settings, "mixed-port", 0) <= 0 {
		return "", errors.New("enable a mixed port before enabling system proxy")
	}
	endpoint := fmt.Sprintf("127.0.0.1:%v", a.settings["mixed-port"])
	if runtime.GOOS != "windows" {
		return a.system(method, endpoint)
	}
	if method == "proxy-status" {
		owned, e := a.proxyOwned()
		return fmt.Sprint(owned), e
	}
	host := scalar(a.settings, "staticSystemProxyHost")
	if host == "" {
		host = "127.0.0.1"
	}
	port := fmt.Sprint(a.settings["mixed-port"])
	server := net.JoinHostPort(strings.Trim(host, "[]"), port)
	var bypass struct{ Bypass []string }
	if e := yaml.Unmarshal([]byte(scalar(a.settings, "bypassText")), &bypass); e != nil {
		return "", e
	}
	var target []any
	if a.settings["systemProxyType"] == "PAC" {
		path, e := a.ensurePAC()
		if e != nil {
			return "", e
		}
		target = []any{0, nil, nil, path}
	} else {
		if a.settings["specifyHttpProxyProtocol"] == true {
			server = "http=" + server + ";https=" + server
		}
		target = []any{1, server, strings.Join(bypass.Bypass, ";"), nil}
	}
	b, e := json.Marshal(target)
	if e != nil {
		return "", e
	}
	result, e := a.system("proxy-on", string(b))
	if e == nil && a.settings["systemProxyType"] != "PAC" {
		a.stopPAC()
	}
	return result, e
}
