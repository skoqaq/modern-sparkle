package main

import (
	"errors"
	"fmt"
	"maps"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/robfig/cron/v3"
	qrcode "github.com/skip2/go-qrcode"
	"go.yaml.in/yaml/v3"
)

func webAddress(value string) bool {
	u, e := url.Parse(value)
	return e == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Host != ""
}

func (a *App) profileAction(method string, q Args) (any, error) {
	i, err := findProfile(a.catalog, q.ID)
	if err != nil {
		return nil, err
	}
	p := a.catalog.Files[i]
	path := filepath.Join(a.profiles, p.Time)
	switch method {
	case "profile-model", "profile-model-save":
		return a.profileModel(path, q, method == "profile-model-save")
	case "profile-info":
		return map[string]any{"name": p.Name, "url": p.URL, "interval": p.Interval, "headers": scalar(p.More, "headers"), "cron": scalar(p.More, "cron"), "homeWeb": scalar(p.More, "homeWeb")}, nil
	case "profile-settings":
		data, ok := q.Value.(map[string]any)
		if !ok {
			return nil, errors.New("invalid profile settings")
		}
		name, address := strings.TrimSpace(scalar(data, "name")), strings.TrimSpace(scalar(data, "url"))
		interval, e := strconv.Atoi(fmt.Sprint(data["interval"]))
		if name == "" || (address != "" && !webAddress(address)) || e != nil || interval < 0 {
			return nil, errors.New("enter a name, a valid subscription URL and a non-negative update interval")
		}
		schedule := strings.TrimSpace(scalar(data, "cron"))
		if schedule != "" {
			if _, e := cron.ParseStandard(schedule); e != nil {
				return nil, e
			}
		}
		old := p
		p.More = maps.Clone(p.More)
		if p.More == nil {
			p.More = map[string]any{}
		}
		p.Name, p.URL, p.Interval = name, address, interval
		for _, key := range []string{"headers", "cron"} {
			if v := scalar(data, key); v != "" {
				p.More[key] = v
			} else {
				delete(p.More, key)
			}
		}
		a.catalog.Files[i] = p
		if e := a.save(); e != nil {
			a.catalog.Files[i] = old
			return nil, e
		}
		return nil, nil
	case "profile-copy":
		if strings.TrimSpace(q.Name) == "" {
			return nil, errors.New("enter a name")
		}
		b, e := os.ReadFile(path)
		if e != nil {
			return nil, e
		}
		return a.commitProfile("import", -1, Profile{Name: q.Name, Time: fmt.Sprintf("%d.yml", time.Now().UnixNano())}, b)
	case "profile-reveal":
		return a.system("reveal-file", path)
	case "profile-external":
		return a.system("open-folder", path)
	case "profile-home":
		address := scalar(p.More, "homeWeb")
		if !webAddress(address) {
			return nil, errors.New("no profile home page")
		}
		return a.system("open-url", address)
	case "profile-qr":
		if !webAddress(p.URL) {
			return nil, errors.New("no subscription URL")
		}
		value := p.URL
		if q.Key == "scheme" {
			value = "clash://install-config?url=" + strings.ReplaceAll(url.QueryEscape(value), "+", "%20")
		}
		return qrcode.Encode(value, qrcode.Medium, -5)
	case "profile-parsers":
		var doc struct{ Parsers []map[string]any }
		if e := yaml.Unmarshal([]byte(a.downloadSettings().parsers), &doc); e != nil {
			return nil, e
		}
		matches := []string{}
		for _, rule := range doc.Parsers {
			exact, pattern := scalar(rule, "url"), scalar(rule, "reg")
			if exact != "" {
				if exact == p.URL {
					matches = append(matches, exact)
				}
				continue
			}
			if pattern != "" {
				if rx, e := regexp.Compile(pattern); e == nil && rx.MatchString(p.URL) {
					matches = append(matches, pattern)
				}
			}
		}
		return matches, nil
	case "profile-diff":
		paths := []string{companion(path, ".base"), companion(path, ".change")}
		before := make([][]byte, 2)
		for n, f := range paths {
			before[n], err = previousFile(f)
			if err != nil {
				return nil, err
			}
		}
		switch q.Key {
		case "init":
			if before[0] != nil || before[1] != nil {
				return nil, errors.New("diff files already exist")
			}
			b, e := os.ReadFile(path)
			if e != nil {
				return nil, e
			}
			if e = commitChanges([]fileChange{{paths[0], nil, b}, {paths[1], nil, b}}); e != nil {
				return nil, e
			}
			before = [][]byte{b, b}
		case "delete":
			changes := []fileChange{}
			for n, f := range paths {
				if before[n] != nil {
					if e := os.Remove(f); e != nil {
						return nil, errors.Join(e, restoreChanges(changes))
					}
					changes = append(changes, fileChange{path: f, before: before[n]})
				}
			}
			return nil, nil
		case "save":
			if before[0] == nil || before[1] == nil {
				return nil, errors.New("initialize diff files first")
			}
			if _, e := decodeMapping([]byte(q.Text)); e != nil {
				return nil, e
			}
			return nil, atomicFile(paths[1], []byte(q.Text))
		}
		return map[string]any{"exists": before[0] != nil || before[1] != nil, "base": string(before[0]), "change": string(before[1])}, nil
	case "profile-add-rule":
		rule := strings.TrimSpace(q.Text)
		if rule == "" || strings.ContainsAny(rule, "\r\n") {
			return nil, errors.New("enter a valid rule")
		}
		parts := strings.Split(rule, ",")
		if len(parts) < 2 || strings.TrimSpace(parts[0]) == "" || strings.TrimSpace(parts[1]) == "" {
			return nil, errors.New("invalid rule format")
		}
		raw, e := a.dispatch("read", Args{ID: q.ID})
		if e != nil {
			return nil, e
		}
		var doc yaml.Node
		if e = yaml.Unmarshal([]byte(raw.(string)), &doc); e != nil {
			return nil, e
		}
		if len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
			return nil, errors.New("profile must be a mapping")
		}
		fields := doc.Content[0]
		index := -1
		for n := 0; n < len(fields.Content); n += 2 {
			if fields.Content[n].Value == "rules" {
				index = n + 1
				break
			}
		}
		var seq *yaml.Node
		if index >= 0 && fields.Content[index].Kind == yaml.SequenceNode {
			seq = fields.Content[index]
		} else {
			seq = &yaml.Node{Kind: yaml.SequenceNode}
			if index < 0 {
				fields.Content = append(fields.Content, &yaml.Node{Kind: yaml.ScalarNode, Value: "rules"}, seq)
			} else {
				fields.Content[index] = seq
			}
		}
		for _, existing := range seq.Content {
			if strings.TrimSpace(existing.Value) == rule {
				return map[string]any{"added": false, "rule": rule}, nil
			}
		}
		item := &yaml.Node{Kind: yaml.ScalarNode, Value: rule}
		seq.Content = append([]*yaml.Node{item}, seq.Content...)
		b, e := yaml.Marshal(&doc)
		if e != nil {
			return nil, e
		}
		if _, e = a.writeProfile("edit", Args{ID: q.ID, Text: string(b)}); e != nil {
			return nil, e
		}
		return map[string]any{"added": true, "rule": rule}, nil
	case "profile-section":
		if !slices.Contains([]string{"proxies", "proxy-groups", "rules", "proxy-providers", "rule-providers"}, q.Key) {
			return nil, errors.New("unknown section")
		}
		raw, e := a.dispatch("read", Args{ID: q.ID})
		if e != nil {
			return nil, e
		}
		var doc yaml.Node
		if e = yaml.Unmarshal([]byte(raw.(string)), &doc); e != nil {
			return nil, e
		}
		if len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
			return nil, errors.New("profile must be a mapping")
		}
		fields := doc.Content[0]
		index := -1
		for n := 0; n < len(fields.Content); n += 2 {
			if fields.Content[n].Value == q.Key {
				index = n + 1
				break
			}
		}
		var node yaml.Node
		if q.Value == nil {
			if index >= 0 {
				node = *fields.Content[index]
			} else if strings.HasSuffix(q.Key, "providers") {
				node.Kind = yaml.MappingNode
			} else {
				node.Kind = yaml.SequenceNode
			}
			b, e := yaml.Marshal(&node)
			return string(b), e
		}
		value, ok := q.Value.(string)
		if !ok {
			return nil, errors.New("expected YAML text")
		}
		if e = yaml.Unmarshal([]byte(value), &node); e != nil {
			return nil, e
		}
		kind := yaml.SequenceNode
		if strings.HasSuffix(q.Key, "providers") {
			kind = yaml.MappingNode
		}
		if len(node.Content) != 1 || node.Content[0].Kind != kind {
			return nil, fmt.Errorf("invalid YAML for %s", q.Key)
		}
		if index < 0 {
			fields.Content = append(fields.Content, &yaml.Node{Kind: yaml.ScalarNode, Value: q.Key}, node.Content[0])
		} else {
			fields.Content[index] = node.Content[0]
		}
		b, e := yaml.Marshal(&doc)
		if e != nil {
			return nil, e
		}
		return a.writeProfile("edit", Args{ID: q.ID, Text: string(b)})
	}
	return nil, errors.New("unknown profile action")
}
