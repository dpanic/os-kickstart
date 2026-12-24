package tui

import (
	"context"
	"fmt"
	"io"
	"io/fs"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	kickembed "github.com/dpanic/os-kickstart/internal/embed"
	"github.com/dpanic/os-kickstart/internal/modules"
	"github.com/dpanic/os-kickstart/internal/runner"
)

// Exit codes of the program.
const (
	exitFailed      = 1
	exitInterrupted = 130
)

// job is the one run of scripts. The UI is copied on every update and can end at any
// moment, so what must be stopped and cleaned up after it lives behind this pointer.
type job struct {
	ctx    context.Context
	cancel context.CancelFunc
	send   func(tea.Msg)
	turn   chan struct{} // holds a token while a script runs; guards results and kept

	groups  []modules.ScriptGroup
	results []scriptResult
	err     error // why nothing was started

	logDir  string
	tmpDir  string
	cleanup func()
	kept    bool // a script that could not be stopped may still use tmpDir
}

// scriptResult is the outcome of one script of the job.
type scriptResult struct {
	runner.Result
	labels []string
	err    error // why the script did not start
}

func newJob() *job {
	ctx, cancel := context.WithCancel(context.Background())
	return &job{ctx: ctx, cancel: cancel, send: func(tea.Msg) {}, turn: make(chan struct{}, 1)}
}

// prepare makes the folders that the scripts and their logs need.
func (j *job) prepare(assets fs.FS) error {
	logDir, err := runner.LogDir()
	if err != nil {
		return err
	}
	tmpDir, cleanup, err := kickembed.Extract(assets)
	if err != nil {
		return err
	}
	j.logDir, j.tmpDir, j.cleanup = logDir, tmpDir, cleanup
	return nil
}

// run executes one script. It returns when the script has ended or could not be stopped.
func (j *job) run(g modules.ScriptGroup, p runner.Params) scriptResult {
	j.turn <- struct{}{}
	defer func() { <-j.turn }()

	res := scriptResult{Result: runner.Result{Module: g.Script, ExitCode: -1, Interrupted: true}, labels: g.Labels}
	if j.ctx.Err() != nil {
		return res
	}
	r, err := runner.Run(j.ctx, p)
	if err != nil {
		r = runner.Result{Module: g.Script, ExitCode: -1}
	}
	res = scriptResult{Result: r, labels: g.Labels, err: err}
	j.kept = j.kept || r.Alive
	j.results = append(j.results, res)
	return res
}

// close stops a script that still runs and then removes the extracted files.
func (j *job) close() {
	j.cancel()
	j.turn <- struct{}{}
	defer func() { <-j.turn }()
	if j.cleanup != nil && !j.kept {
		j.cleanup()
		j.cleanup = nil
	}
}

// exitCode is for after close.
func (j *job) exitCode() int {
	if j.err != nil {
		return exitFailed
	}
	code := 0
	for _, r := range j.results {
		if r.Interrupted {
			return exitInterrupted
		}
		if !r.ok() {
			code = exitFailed
		}
	}
	if len(j.results) < len(j.groups) {
		return exitInterrupted
	}
	return code
}

// report prints what is left to know once the UI is gone. It is for after close.
func (j *job) report(w io.Writer) {
	if j.err != nil {
		fmt.Fprintf(w, "Nothing was started: %v\n", j.err)
		return
	}
	if len(j.groups) == 0 {
		return
	}
	for i, g := range j.groups {
		status := "not started"
		if i < len(j.results) {
			status = j.results[i].status()
		}
		fmt.Fprintf(w, "%s  %s (%s)\n", status, g.Script, strings.Join(g.Labels, ", "))
	}
	if j.kept {
		fmt.Fprintln(w, j.aliveNote())
	}
	if j.logDir != "" {
		fmt.Fprintf(w, "Logs: %s\n", j.logDir)
	}
}

func (j *job) aliveNote() string {
	return fmt.Sprintf("A script could not be stopped and may still run. Its files stay in %s. Look for it with: ps aux | grep %s", j.tmpDir, j.tmpDir)
}

func (r scriptResult) ok() bool {
	return r.err == nil && !r.Interrupted && r.ExitCode == 0
}

func (r scriptResult) status() string {
	switch {
	case r.ok():
		return "OK"
	case r.err != nil:
		return "failed: " + r.err.Error()
	case r.Alive:
		return "could not be stopped"
	case r.Interrupted:
		return "stopped"
	}
	return fmt.Sprintf("failed (exit %d)", r.ExitCode)
}
