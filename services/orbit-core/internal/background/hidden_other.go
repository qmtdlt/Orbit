//go:build !windows

package background

import "os/exec"

func Hide(*exec.Cmd) {}
