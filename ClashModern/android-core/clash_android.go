package main

/*
#include <stdlib.h>
*/
import "C"
import "unsafe"

//export CmClashStart
func CmClashStart(
	homeDir *C.char,
	configPath *C.char,
	controllerAddr *C.char,
	secret *C.char,
	tunFd C.int,
	memLimitMb C.int,
) *C.char {
	err := StartCore(
		C.GoString(homeDir),
		C.GoString(configPath),
		C.GoString(controllerAddr),
		C.GoString(secret),
		int(tunFd),
		int(memLimitMb),
	)
	if err != nil {
		return C.CString(err.Error())
	}
	return nil
}

//export CmClashStop
func CmClashStop() {
	StopCore()
}

//export CmClashIsRunning
func CmClashIsRunning() C.int {
	if IsRunning() {
		return 1
	}
	return 0
}

//export CmClashForceGC
func CmClashForceGC() {
	ForceGC()
}

//export CmClashVersion
func CmClashVersion() *C.char {
	return C.CString(VersionString())
}

//export CmClashFreeString
func CmClashFreeString(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func main() {}
