// Package engine runs items: one component is one run of a script with one result. It has no UI;
// the menu and the command line both use it.
package engine

import (
	"context"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/dpanic/os-kickstart/internal/detect"
	kickembed "github.com/dpanic/os-kickstart/internal/embed"
	"github.com/dpanic/os-kickstart/internal/modules"
	"github.com/dpanic/os-kickstart/internal/record"
	"github.com/dpanic/os-kickstart/internal/runner"
	"github.com/dpanic/os-kickstart/internal/sudo"
)

// Mode is what to do with the items.
type Mode int

// The modes.
const (
	Install Mode = iota
	Update
	Uninstall
)

func (m Mode) String() string { return [...]string{"install", "update", "uninstall"}[m] }

// flag is how a script is told the mode.
func (m Mode) flag() string { return [...]string{"", "--update", "--uninstall"}[m] }

// Args returns the arguments that the script of the item gets.
func Args(m modules.Module, mode Mode) []string {
	return slices.DeleteFunc([]string{m.Component, mode.flag()}, func(arg string) bool { return arg == "" })
}

// Inputs is what the user typed in. The webhook is a secret.
type Inputs struct {
	Name, Email, Webhook string
}

// Config is what all runs of the program share.
type Config struct {
	Assets  fs.FS
	Version string
	State   record.State
}

// Step is one run of a script. Items that share a component share the step.
type Step struct {
	Items []modules.Module
}

// Label returns the names of the items.
func (s Step) Label() string { return strings.Join(labels(s.Items), ", ") }

func labels(items []modules.Module) []string {
	names := make([]string, len(items))
	for i, m := range items {
		names[i] = m.Label
	}
	return names
}

// Steps returns the runs that the items need, in the order of the items.
func Steps(items []modules.Module) []Step {
	var steps []Step
	for _, m := range items {
		at := slices.IndexFunc(steps, func(s Step) bool { return s.Items[0].RecordID == m.RecordID })
		if at < 0 {
			steps = append(steps, Step{Items: []modules.Module{m}})
		} else {
			steps[at].Items = append(steps[at].Items, m)
		}
	}
	return steps
}

// AskSudo returns the names of the items that lead to a call of sudo.
func AskSudo(items []modules.Module, mode Mode) []string {
	return labels(slices.DeleteFunc(slices.Clone(items), func(m modules.Module) bool {
		return !m.AsksSudo(runtime.GOOS, mode == Uninstall, detect.Found)
	}))
}

// Event is a piece of news from Do.
type Event struct {
	Step   int
	Line   string  // a line of output, unless one of the next two is set
	Begins bool    // the step starts now
	Result *Result // the step has ended
}

// Run is the one run of the program. A UI can end at any moment, so what must be stopped and
// cleaned up after it lives here.
type Run struct {
	cfg    Config
	ctx    context.Context
	cancel context.CancelFunc
	busy   chan struct{} // holds a token while Do works; guards what is below steps

	steps  []Step
	mode   Mode
	inputs Inputs

	results    []Result
	err        error // why nothing was started
	historyErr error
	tmpDir     string
	cleanup    func()
	kept       bool // a script that could not be stopped may still use tmpDir
}

// New returns a run with nothing to do yet.
func New(cfg Config) *Run {
	ctx, cancel := context.WithCancel(context.Background())
	return &Run{cfg: cfg, ctx: ctx, cancel: cancel, busy: make(chan struct{}, 1)}
}

// Plan sets what Do will do.
func (r *Run) Plan(items []modules.Module, mode Mode, in Inputs) {
	r.steps, r.mode, r.inputs = Steps(items), mode, in
}

// Steps returns the plan.
func (r *Run) Steps() []Step { return r.steps }

// Fail notes why nothing can be started.
func (r *Run) Fail(err error) { r.err = err }

// Do runs the steps one after the other; a failed one does not stop the next. It returns when all
// of them have ended, or after Stop. It calls on for one event at a time.
func (r *Run) Do(on func(Event)) {
	r.busy <- struct{}{}
	defer func() { <-r.busy }()
	if r.ctx.Err() != nil {
		return
	}
	if r.err = os.MkdirAll(r.LogDir(), 0o700); r.err != nil {
		return
	}
	if r.tmpDir, r.cleanup, r.err = kickembed.Extract(r.cfg.Assets); r.err != nil {
		return
	}
	if slices.ContainsFunc(r.steps, func(s Step) bool { return len(AskSudo(s.Items, r.mode)) > 0 }) {
		go sudo.KeepAlive(r.ctx)
	}
	for i, s := range r.steps {
		if r.ctx.Err() != nil {
			return
		}
		on(Event{Step: i, Begins: true})
		res := r.step(s, func(line string) { on(Event{Step: i, Line: line}) })
		r.kept = r.kept || res.Alive
		r.results = append(r.results, res)
		on(Event{Step: i, Result: &res})
	}
}

// step runs the script of one component. It returns when the script has ended or could not be stopped.
func (r *Run) step(s Step, onLine func(string)) Result {
	m := s.Items[0]
	started := time.Now()
	var reason string
	res, err := runner.Run(r.ctx, runner.Params{
		TmpDir:  r.tmpDir,
		Script:  m.Script,
		Args:    Args(m, r.mode),
		Env:     r.env(m),
		LogDir:  r.LogDir(),
		LogName: m.RecordID,
		Sudo:    m.Root,
		OnLine: func(line string) {
			if text, ok := reasonIn(line); ok {
				reason = text
			}
			onLine(line)
		},
	})
	if err != nil {
		res.ExitCode = -1
	}
	out := Result{Items: s.Items, Exit: res.ExitCode, Err: err, Stopped: res.Interrupted, Alive: res.Alive, Log: res.LogFile, Duration: res.Duration}
	if !out.OK() {
		out.Reason = reason
	}

	var entries []record.Entry
	for _, item := range s.Items {
		entries = append(entries, record.Entry{
			Time: started.UTC().Truncate(time.Second), Version: r.cfg.Version, ID: item.ID, Action: r.mode.String(), Exit: res.ExitCode, Log: res.LogFile,
		})
	}
	if err := r.cfg.State.Append(entries...); err != nil {
		r.historyErr = err
	}
	return out
}

// env is what a script gets from the program. Every name is always set, so that nothing comes
// through from the user's own environment.
func (r *Run) env(m modules.Module) map[string]string {
	env := map[string]string{
		"KICKSTART_ID":         m.RecordID,
		"KICKSTART_STATE_DIR":  r.cfg.State.Dir(m),
		"KICKSTART_USER_NAME":  "",
		"KICKSTART_USER_EMAIL": "",
		"KICKSTART_WEBHOOK":    "",
	}
	if r.mode == Uninstall {
		return env
	}
	if slices.Contains(m.Inputs, modules.InputGitIdentity) {
		env["KICKSTART_USER_NAME"], env["KICKSTART_USER_EMAIL"] = r.inputs.Name, r.inputs.Email
	}
	if slices.Contains(m.Inputs, modules.InputWebhook) {
		env["KICKSTART_WEBHOOK"] = r.inputs.Webhook
	}
	return env
}

// Stop ends the running script, and no further one starts. It does not wait.
func (r *Run) Stop() { r.cancel() }

// Close stops a script that still runs, waits for its end and then removes the extracted files.
// What follows below is for after Close.
func (r *Run) Close() {
	r.cancel()
	r.busy <- struct{}{}
	defer func() { <-r.busy }()
	if r.cleanup != nil && !r.kept {
		r.cleanup()
		r.cleanup = nil
	}
}

// Results returns the outcome of every step that was started.
func (r *Run) Results() []Result { return r.results }

// Err returns why nothing was started.
func (r *Run) Err() error { return r.err }

// LogDir returns the folder of the logs.
func (r *Run) LogDir() string { return filepath.Join(r.cfg.State.User, "logs") }

func (r *Run) aliveNote() string {
	return fmt.Sprintf("A script could not be stopped and may still run. Its files stay in %s. Look for it with: ps aux | grep %s", r.tmpDir, r.tmpDir)
}
