//go:build linux && !android

package cxcore

import (
	"os/exec"
	"syscall"
)

// The embedded core died with the host; concord must too, or a killed
// host leaves an orphan holding the mixed port and the supervisor's
// restart lands on a different port.
func tieChildToParent(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
}
