package runner

import (
	"context"
	"errors"
	"os/exec"
	"strconv"
	"syscall"
	"time"
)

const (
	killWait = 5 * time.Second
	stopPoll = 50 * time.Millisecond
	// deniedPolls is how often a signal must be refused in a row before sudo sends it. macOS also
	// refuses it for a moment when the group holds only ended processes.
	deniedPolls = 4
)

// stopGroup ends a process group: it asks first and kills what is left after wait. It reports
// whether the group is gone, and whether that took a kill.
func stopGroup(pgid int, wait time.Duration) (gone, forced bool) {
	if signalGroup(pgid, syscall.SIGTERM, wait) {
		return true, false
	}
	return signalGroup(pgid, syscall.SIGKILL, killWait), true
}

// signalGroup sends sig and reports whether the group ended within limit.
func signalGroup(pgid int, sig syscall.Signal, limit time.Duration) bool {
	deadline := time.Now().Add(limit)
	err := syscall.Kill(-pgid, sig)
	// A script that the terminal has stopped acts on the signal only after it continues.
	_ = syscall.Kill(-pgid, syscall.SIGCONT)

	for denied := 0; ; {
		if errors.Is(err, syscall.ESRCH) {
			return true
		}
		if errors.Is(err, syscall.EPERM) {
			// Only processes of root are left, and a normal user cannot signal those.
			if denied++; denied == deniedPolls {
				sudoKill(pgid, sig)
			}
		} else {
			denied = 0
		}
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(stopPoll)
		err = syscall.Kill(-pgid, 0)
	}
}

func sudoKill(pgid int, sig syscall.Signal) {
	ctx, cancel := context.WithTimeout(context.Background(), killWait)
	defer cancel()
	// kill of procps takes a group only in this form: it refuses `-s 15 -- -PGID`. A failure shows as
	// a group that does not end.
	_ = exec.CommandContext(ctx, "sudo", "-n", "kill", "-"+strconv.Itoa(int(sig)), "--", "-"+strconv.Itoa(pgid)).Run()
}
