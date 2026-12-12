//go:build !unix

package acp

import "os/exec"

func configureProcess(*exec.Cmd) {}
