package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"time"
)

const defaultMMDB = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb"

type geoDownload struct {
	reader          io.Reader
	total, received int64
	last            int
	notify          func(int)
}

func (g *geoDownload) Read(p []byte) (int, error) {
	n, err := g.reader.Read(p)
	g.received += int64(n)
	percent := int(min(99, g.received*100/g.total))
	if percent != g.last {
		g.last = percent
		g.notify(percent)
	}
	return n, err
}
func (a *App) updateMMDB(address, license string, notify func(int)) error {
	const maxSize = 128 << 20
	if address == "" {
		address = defaultMMDB
	}
	source := address
	basicUser, basicPass := "", ""
	trimmedLicense := strings.TrimSpace(license)
	if trimmedLicense != "" {
		if id, key, ok := strings.Cut(trimmedLicense, ":"); ok {
			id = strings.TrimSpace(id)
			key = strings.TrimSpace(key)
			if id == "" || key == "" {
				return errors.New("invalid MaxMind account_id:license_key")
			}
			source = "https://download.maxmind.com/geoip/databases/GeoLite2-Country/download?suffix=tar.gz"
			basicUser, basicPass = id, key
		} else {
			source = "https://download.maxmind.com/app/geoip_download?edition_id=GeoLite2-Country&suffix=tar.gz&license_key=" + url.QueryEscape(trimmedLicense)
		}
	}
	u, err := url.Parse(source)
	loopback := u != nil && (u.Hostname() == "127.0.0.1" || u.Hostname() == "::1" || strings.EqualFold(u.Hostname(), "localhost"))
	if err != nil || u.Host == "" || (u.Scheme != "https" && !(u.Scheme == "http" && loopback)) {
		return errors.New("invalid GeoIP download URL")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 75*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", source, nil)
	if err != nil {
		return errors.New("invalid GeoIP download URL")
	}
	if basicUser != "" {
		req.SetBasicAuth(basicUser, basicPass)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return errors.New("GeoIP download failed")
	}
	defer res.Body.Close()
	if res.StatusCode/100 != 2 {
		return fmt.Errorf("GeoIP download returned HTTP %d", res.StatusCode)
	}
	var data io.Reader = res.Body
	if notify != nil && res.ContentLength > 0 {
		data = &geoDownload{reader: res.Body, total: res.ContentLength, notify: notify, last: -1}
	}
	if license != "" {
		gz, err := gzip.NewReader(data)
		if err != nil {
			return err
		}
		defer gz.Close()
		ar := tar.NewReader(io.LimitReader(gz, maxSize*2))
		for {
			h, err := ar.Next()
			if err != nil {
				return errors.New("GeoLite2-Country.mmdb missing from archive")
			}
			if h.Typeflag == tar.TypeReg && filepath.Base(h.Name) == "GeoLite2-Country.mmdb" {
				data = ar
				break
			}
		}
	}
	b, err := io.ReadAll(io.LimitReader(data, maxSize+1))
	if err != nil {
		return err
	}
	if len(b) > maxSize || !bytes.Contains(b[max(0, len(b)-(128<<10)):], []byte("\xab\xcd\xefMaxMind.com")) {
		return errors.New("invalid MaxMind database")
	}
	if err := a.replaceDatabase(b); err != nil {
		return err
	}
	if notify != nil {
		notify(100)
	}
	a.settings["geoURL"] = strings.TrimSpace(address)
	a.settings["geoLicense"] = license
	return a.persistSettings()
}
