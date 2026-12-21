//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
)

func quiet(cmd *exec.Cmd) { cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true} }

// PowerShell 7 is optional on end user machines, so fall back to the inbox shell.
func windowsShell() string {
	for _, base := range []string{os.Getenv("ProgramW6432"), os.Getenv("ProgramFiles")} {
		if base == "" {
			continue
		}
		modern := filepath.Join(base, "PowerShell", "7", "pwsh.exe")
		if _, err := os.Stat(modern); err == nil {
			return modern
		}
	}
	legacy := filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	if _, err := os.Stat(legacy); err == nil {
		return legacy
	}
	if found, err := exec.LookPath("powershell.exe"); err == nil {
		return found
	}
	return ""
}
