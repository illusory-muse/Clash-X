//go:build !windows

package main

import (
	"syscall"
	"time"

	"clashx/core/internal/cxcore"
)

func processAlive(pid int) bool {
	if pid <= 0 {
		return true
	}
	err := syscall.Kill(pid, 0)
	return err == nil || err == syscall.EPERM
}

func watchParent(pid int) {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		if !processAlive(pid) {
			cxcore.Shutdown()
			return
		}
	}
}
