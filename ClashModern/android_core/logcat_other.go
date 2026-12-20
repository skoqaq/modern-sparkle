//go:build !android

package main

// startLogcatBridge is a no-op off Android: there is no liblog to talk to.
func startLogcatBridge() {}
