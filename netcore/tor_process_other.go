//go:build !windows

package onecore

import "os/exec"

func hideWindow(cmd *exec.Cmd) {}
