package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"regexp"
	"strconv"
	"strings"
)

func commandParts(line string) ([]string, byte, string, error) {
	var keys []string
	var buf strings.Builder
	quoted := false
	for i := 0; i < len(line); i++ {
		c := line[i]
		if c == '(' && !quoted {
			quoted = true
			continue
		}
		if c == ')' && quoted {
			quoted = false
			continue
		}
		if !quoted {
			if c == '.' {
				keys = append(keys, buf.String())
				buf.Reset()
				continue
			}
			if c == '=' || c == '+' || (c == '-' && i == len(line)-1) {
				keys = append(keys, buf.String())
				return keys, c, line[i+1:], nil
			}
		}
		buf.WriteByte(c)
	}
	return nil, 0, "", errors.New("invalid parser command: " + line)
}
func commandValue(raw string, config map[string]any) (any, error) {
	if strings.HasPrefix(raw, "[]") {
		op, rx, _ := strings.Cut(raw[2:], "|")
		if op == "proxyNames" || op == "shuffledProxyNames" || op == "groupNames" {
			r, e := regexp.Compile(rx)
			if e != nil {
				return nil, e
			}
			key := "proxies"
			if op == "groupNames" {
				key = "proxy-groups"
			}
			nodes, _ := config[key].([]any)
			var values []any
			for _, n := range nodes {
				m, _ := n.(map[string]any)
				name := scalar(m, "name")
				if r.MatchString(name) {
					values = append(values, name)
				}
			}
			if op == "shuffledProxyNames" {
				rand.Shuffle(len(values), func(i, j int) { values[i], values[j] = values[j], values[i] })
			}
			return values, nil
		}
	}
	var value any
	if json.Unmarshal([]byte(raw), &value) != nil {
		value = raw
	}
	return value, nil
}
func updatePath(node any, path []string, op byte, v any) (any, error) {
	k := path[0]
	if arr, ok := node.([]any); ok {
		i, err := strconv.Atoi(k)
		if err != nil {
			i = -1
			for n, entry := range arr {
				m, _ := entry.(map[string]any)
				if scalar(m, "name") == k {
					i = n
					break
				}
			}
		}
		if len(path) == 1 && op == '+' {
			if i < 0 || i > len(arr) {
				return nil, fmt.Errorf("unknown insertion position %q", k)
			}
			items, ok := v.([]any)
			if !ok {
				items = []any{v}
			}
			res := make([]any, 0, len(arr)+len(items))
			res = append(res, arr[:i]...)
			res = append(res, items...)
			return append(res, arr[i:]...), nil
		}
		if i < 0 || i >= len(arr) {
			if op == '-' {
				return arr, nil
			}
			return nil, fmt.Errorf("unknown array entry %q", k)
		}
		if len(path) == 1 {
			if op == '-' {
				return append(arr[:i], arr[i+1:]...), nil
			}
			arr[i] = v
			return arr, nil
		}
		arr[i], err = updatePath(arr[i], path[1:], op, v)
		return arr, err
	}
	m, ok := node.(map[string]any)
	if !ok {
		if node != nil {
			return nil, fmt.Errorf("expected mapping before %q", k)
		}
		m = map[string]any{}
	}
	if len(path) == 1 {
		if op == '-' {
			delete(m, k)
		} else {
			m[k] = v
		}
		return m, nil
	}
	child := m[k]
	if child == nil {
		if _, e := strconv.Atoi(path[1]); e == nil {
			child = []any{}
		}
	}
	next, e := updatePath(child, path[1:], op, v)
	if e == nil {
		m[k] = next
	}
	return m, e
}
func parserCommands(config map[string]any, commands []any) error {
	for _, command := range commands {
		line, ok := command.(string)
		if !ok {
			return errors.New("parser commands must be strings")
		}
		path, op, raw, e := commandParts(line)
		if e != nil {
			return e
		}
		v, e := commandValue(raw, config)
		if e != nil {
			return e
		}
		if _, e = updatePath(config, path, op, v); e != nil {
			return e
		}
	}
	return nil
}
