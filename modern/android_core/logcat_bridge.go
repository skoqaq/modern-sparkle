//go:build android

// logcat_bridge.go forwards every mihomo log event to Android logcat. The JNI
// process's stderr goes to /dev/null, so without this bridge core-side errors
// (tun setup, outbound dials, rule problems) are completely invisible while
// the VPN reports Running.
package main

/*
#include <stdlib.h>
#include <android/log.h>
#cgo android LDFLAGS: -llog
*/
import "C"

import (
	"sync"
	"unsafe"

	M "github.com/metacubex/mihomo/log"
)

const logcatTag = "ClashModernCore"

var (
	logcatOnce sync.Once
)

func androidLog(prio C.int, line string) {
	cLine := C.CString(line)
	cTag := C.CString(logcatTag)
	C.__android_log_write(prio, cTag, cLine)
	C.free(unsafe.Pointer(cLine))
	C.free(unsafe.Pointer(cTag))
}

func startLogcatBridge() {
	logcatOnce.Do(func() {
		sub := M.Subscribe()
		go func() {
			for event := range sub {
				var prio C.int
				switch event.LogLevel {
				case M.DEBUG:
					prio = C.ANDROID_LOG_DEBUG
				case M.WARNING:
					prio = C.ANDROID_LOG_WARN
				case M.ERROR, M.SILENT:
					prio = C.ANDROID_LOG_ERROR
				default:
					prio = C.ANDROID_LOG_INFO
				}
				androidLog(prio, event.Payload)
			}
		}()
	})
}
