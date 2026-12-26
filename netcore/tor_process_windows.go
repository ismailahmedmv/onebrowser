//go:build windows

package onecore

import (
	"os/exec"
	"syscall"
)

// hideWindow keeps tor.exe from opening a console window.
func hideWindow(cmd *exec.Cmd) {
	const createNoWindow = 0x08000000
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
}
