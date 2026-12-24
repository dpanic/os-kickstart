// Package sudo gets the password for sudo before a run and keeps it valid, because
// scripts run in the background and can never ask for it themselves.
package sudo

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"time"
)

var (
	// ErrMissing means that this machine has no sudo command.
	ErrMissing = errors.New("sudo is not installed. Install it, then start kickstart again")
	// ErrRefused means that sudo gave no access.
	ErrRefused = errors.New("sudo did not accept the password. Check that `sudo -v` works for this user, then start kickstart again")
	// ErrAlwaysAsks means that sudo does not remember the password.
	ErrAlwaysAsks = errors.New("sudo asks for the password on every call here, and a script in the background cannot answer. " +
		"Set timestamp_timeout to 15 with `sudo visudo`, then start kickstart again")
)

// Ready reports whether sudo works right now without a password.
func Ready() bool {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, "sudo", "-n", "true").Run() == nil
}

// Prompt asks for the password on the terminal. It is a tea.ExecCommand.
type Prompt struct {
	stdin          io.Reader
	stdout, stderr io.Writer
}

// SetStdin sets where the password comes from.
func (p *Prompt) SetStdin(r io.Reader) { p.stdin = r }

// SetStdout sets where the prompt goes.
func (p *Prompt) SetStdout(w io.Writer) { p.stdout = w }

// SetStderr sets where the messages of sudo go.
func (p *Prompt) SetStderr(w io.Writer) { p.stderr = w }

// Run asks for the password and checks that sudo then works without one.
func (p *Prompt) Run() error {
	if _, err := exec.LookPath("sudo"); err != nil {
		return ErrMissing
	}
	if p.stdout != nil {
		fmt.Fprintln(p.stdout, "The modules you picked change the system, so sudo needs your password once.")
	}
	cmd := exec.Command("sudo", "-v")
	cmd.Stdin, cmd.Stdout, cmd.Stderr = p.stdin, p.stdout, p.stderr
	if err := cmd.Run(); err != nil {
		return ErrRefused
	}
	if !Ready() {
		return ErrAlwaysAsks
	}
	return nil
}

// KeepAlive refreshes the sudo credentials every minute until ctx ends.
func KeepAlive(ctx context.Context) {
	t := time.NewTicker(60 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			Ready()
		}
	}
}
