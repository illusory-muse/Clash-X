//go:build !linux && !android

package cxcore

import "os/exec"

func tieChildToParent(cmd *exec.Cmd) {}
