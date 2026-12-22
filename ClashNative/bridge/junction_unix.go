//go:build !windows

package main

func createJunctionIfNeeded(_, _ string) error {
	return nil
}
