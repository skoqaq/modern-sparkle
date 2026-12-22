//go:build windows

package main

import (
	"fmt"
	"path/filepath"
	"syscall"

	"golang.org/x/sys/windows"
)

const (
	fsctlSetReparsePoint   = 0x000900A4
	ioReparseTagMountPoint = 0xA0000003
	fileFlagOpenReparse    = 0x00200000
)

func createJunction(link, target string) error {
	abs, err := filepath.Abs(target)
	if err != nil {
		return err
	}
	if resolved, e := filepath.EvalSymlinks(abs); e == nil {
		abs = resolved
	}
	subst := utf16z(`\??\` + abs)
	// PathBuffer: substitute + NUL + empty print + NUL
	pathbuf := append(append([]uint16{}, subst...), 0, 0)
	substBytes := uint16(len(subst) * 2)
	reparseDataLen := uint16(8 + len(pathbuf)*2)
	buf := make([]byte, 8+int(reparseDataLen))
	put32(buf[0:], ioReparseTagMountPoint)
	put16(buf[4:], reparseDataLen)
	put16(buf[8:], 0)
	put16(buf[10:], substBytes)
	put16(buf[12:], substBytes+2)
	put16(buf[14:], 0)
	for i, u := range pathbuf {
		put16(buf[16+i*2:], u)
	}

	linkp, err := windows.UTF16PtrFromString(link)
	if err != nil {
		return err
	}
	if err := windows.CreateDirectory(linkp, nil); err != nil {
		return fmt.Errorf("link profiles: %w", err)
	}
	handle, err := windows.CreateFile(
		linkp,
		windows.GENERIC_WRITE,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE,
		nil,
		windows.OPEN_EXISTING,
		windows.FILE_FLAG_BACKUP_SEMANTICS|fileFlagOpenReparse,
		0,
	)
	if err != nil {
		_ = windows.RemoveDirectory(linkp)
		return fmt.Errorf("link profiles: %w", err)
	}
	defer windows.CloseHandle(handle)
	var returned uint32
	if err := windows.DeviceIoControl(
		handle,
		fsctlSetReparsePoint,
		&buf[0],
		uint32(len(buf)),
		nil,
		0,
		&returned,
		nil,
	); err != nil {
		_ = windows.RemoveDirectory(linkp)
		return fmt.Errorf("link profiles: %w", err)
	}
	return nil
}

func utf16z(s string) []uint16 {
	u, _ := syscall.UTF16FromString(s)
	if len(u) > 0 {
		return u[:len(u)-1]
	}
	return u
}

func put16(b []byte, v uint16) {
	b[0] = byte(v)
	b[1] = byte(v >> 8)
}

func put32(b []byte, v uint32) {
	b[0] = byte(v)
	b[1] = byte(v >> 8)
	b[2] = byte(v >> 16)
	b[3] = byte(v >> 24)
}

func createJunctionIfNeeded(link, target string) error {
	return createJunction(link, target)
}
