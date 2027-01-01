package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/robfig/cron/v3"
	"go.yaml.in/yaml/v3"
)

// Downloads run off the request loop. Only that loop may activate the result or modify the catalog.
type subscriptionResult struct {
	profile        Profile
	data, original []byte
	file           os.FileInfo
	err            error
}

func due(p Profile, modified, now time.Time) bool {
	if p.Interval > 0 && now.Sub(modified).Hours() >= float64(p.Interval) {
		return true
	}
	rule, _ := p.More["cron"].(string)
	if rule == "" {
		return false
	}
	schedule, e := cron.ParseStandard(rule)
	if e != nil {
		return false
	}
	return schedule.Next(now.Truncate(time.Minute).Add(-time.Minute)).Equal(now.Truncate(time.Minute))
}
func (a *App) scheduleRefresh(now time.Time, attempts map[string]time.Time, results chan<- subscriptionResult) {
	started := 0
	for _, p := range a.catalog.Files {
		if started == 4 {
			return
		}
		if p.URL == "" || now.Before(attempts[p.Time]) {
			continue
		}
		file, e := os.Stat(filepath.Join(a.profiles, p.Time))
		if e != nil {
			continue
		}
		if rule, _ := p.More["cron"].(string); rule != "" {
			if _, cronErr := cron.ParseStandard(rule); cronErr != nil {
				writeLog(a.root, "gui", fmt.Sprintf("refresh: invalid cron for %s: %v", p.Time, cronErr))
				continue
			}
		}
		if !due(p, file.ModTime(), now) {
			continue
		}
		encoded, e := yaml.Marshal(p)
		if e != nil {
			continue
		}
		// Snapshot all mutable metadata before handing it to another goroutine.
		var copy Profile
		if yaml.Unmarshal(encoded, &copy) != nil {
			continue
		}
		options := a.downloadSettings()
		started++
		attempts[p.Time] = now.Add(time.Minute)
		go func() {
			fresh, b, e := fetchProfile(copy, options)
			results <- subscriptionResult{fresh, b, encoded, file, e}
		}()
	}
}
func (a *App) finishRefresh(r subscriptionResult, attempts map[string]time.Time, now time.Time) {
	i, e := findProfile(a.catalog, r.profile.Time)
	if e != nil {
		return
	}
	current := a.catalog.Files[i]
	encoded, _ := yaml.Marshal(current)
	file, e := os.Stat(filepath.Join(a.profiles, current.Time))
	if e != nil || !os.SameFile(file, r.file) || !file.ModTime().Equal(r.file.ModTime()) || !bytes.Equal(encoded, r.original) {
		return
	}
	if r.err == nil {
		_, r.err = a.commitProfile("refresh", i, r.profile, r.data)
	}
	if r.err != nil {
		hours := current.Interval
		if hours < 1 {
			hours = 1
		}
		attempts[current.Time] = now.Add(time.Duration(hours) * time.Hour)
		fmt.Fprintf(&a.engine.log, "Subscription refresh failed for %s\n", current.Name)
	}
}
