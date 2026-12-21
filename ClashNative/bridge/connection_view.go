package main

import (
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"
)

type counters struct{ upload, download float64 }
type connectionSnapshot struct {
	when              time.Time
	previous          map[string]counters
	rows              []map[string]any
	search            map[string]string
	up, down          float64
	ordered           []map[string]any
	lastText, lastKey string
	lastReverse       bool
}

func (a *App) connectionsView(q Args) (map[string]any, error) {
	s := &a.connections
	if s.when.IsZero() || (!q.Frozen && time.Since(s.when) > 800*time.Millisecond) {
		raw, e := a.engine.request("GET", "/connections", nil)
		if e != nil {
			return nil, e
		}
		data, ok := raw.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("unexpected /connections payload")
		}
		now := time.Now()
		delta := now.Sub(s.when).Seconds()
		counts := map[string]counters{}
		search := map[string]string{}
		rows := []map[string]any{}
		list, _ := data["connections"].([]any)
		for _, item := range list {
			r, ok := item.(map[string]any)
			if !ok {
				continue
			}
			id, _ := r["id"].(string)
			meta, _ := r["metadata"].(map[string]any)
			number := func(k string) float64 { v, _ := r[k].(float64); return v }
			c := counters{number("upload"), number("download")}
			counts[id] = c
			if last, ok := s.previous[id]; ok && delta > 0 {
				r["uploadSpeed"] = max(0, (c.upload-last.upload)/delta)
				r["downloadSpeed"] = max(0, (c.download-last.download)/delta)
			} else {
				r["uploadSpeed"] = 0.
				r["downloadSpeed"] = 0.
			}
			search[id] = strings.ToLower(fmt.Sprint(meta, " ", r["rule"], " ", r["rulePayload"], " ", r["chains"], " ", r["start"], " ", id))
			rows = append(rows, r)
		}
		s.when = now
		s.previous = counts
		s.rows = rows
		s.ordered = nil
		s.search = search
		s.up, _ = data["uploadTotal"].(float64)
		s.down, _ = data["downloadTotal"].(float64)
	}
	out := s.ordered
	if out == nil || q.Key != s.lastKey || q.Reverse != s.lastReverse || q.Text != s.lastText {
		query := strings.ToLower(q.Text)
		var pattern *regexp.Regexp
		if strings.ContainsAny(query, `.*+?^$()[]{}|\`) {
			pattern, _ = regexp.Compile("(?i)" + q.Text)
		}
		out = make([]map[string]any, 0, len(s.rows))
		for _, row := range s.rows {
			id, _ := row["id"].(string)
			str := s.search[id]
			if (pattern != nil && pattern.MatchString(str)) || (pattern == nil && strings.Contains(str, query)) {
				out = append(out, row)
			}
		}
		sort.SliceStable(out, func(i, j int) bool {
			k := q.Key
			switch k {
			case "Time":
				left, _ := out[i]["start"].(string)
				right, _ := out[j]["start"].(string)
				return left < right
			case "Upload Speed", "uploadSpeed":
				k = "uploadSpeed"
			case "Download Speed", "downloadSpeed":
				k = "downloadSpeed"
			case "Upload Traffic", "Upload":
				k = "upload"
			case "Download Traffic", "Download":
				k = "download"
			default:
				lm, _ := out[i]["metadata"].(map[string]any)
				rm, _ := out[j]["metadata"].(map[string]any)
				left, _ := lm["host"].(string)
				if left == "" {
					left, _ = lm["destinationIP"].(string)
				}
				right, _ := rm["host"].(string)
				if right == "" {
					right, _ = rm["destinationIP"].(string)
				}
				return left < right
			}
			left, _ := out[i][k].(float64)
			right, _ := out[j][k].(float64)
			return left > right
		})
		if q.Reverse {
			slices.Reverse(out)
		}
		s.ordered, s.lastText, s.lastKey, s.lastReverse = out, q.Text, q.Key, q.Reverse
	}
	if q.Key == "close-matches" {
		closed := 0
		for _, r := range out {
			id, _ := r["id"].(string)
			if id == "" {
				continue
			}
			if _, e := a.engine.request("DELETE", "/connections/"+url.PathEscape(id), nil); e != nil {
				return nil, e
			}
			closed++
		}
		s.when = time.Time{}
		return map[string]any{"closed": closed}, nil
	}
	start := min(max(q.Offset, 0), len(out))
	limit := q.Limit
	if limit <= 0 || limit > 500 {
		limit = 100
	}
	end := min(start+limit, len(out))
	return map[string]any{"connections": out[start:end], "count": len(out), "total": len(s.rows), "offset": start, "uploadTotal": s.up, "downloadTotal": s.down}, nil
}
