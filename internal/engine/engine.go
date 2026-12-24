// Package engine runs items: one item is one run of a script with one result. It has no UI;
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

	"github.com/dpanic/os-kickstart/v2/internal/detect"
	kickembed "github.com/dpanic/os-kickstart/v2/internal/embed"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/record"
	"github.com/dpanic/os-kickstart/v2/internal/runner"
	"github.com/dpanic/os-kickstart/v2/internal/sudo"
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

// AskSudo returns the names of the items that lead to a call of sudo.
func (c Config) AskSudo(items []modules.Module, mode Mode) []string {
	var names []string
	for _, m := range items {
		if c.AsksSudo(m, mode) {
			names = append(names, m.Label)
		}
	}
	return names
}

// AsksSudo reports whether the item leads to a call of sudo on this machine.
func (c Config) AsksSudo(m modules.Module, mode Mode) bool {
	if m.AsksSudo(runtime.GOOS, mode == Uninstall, detect.Found) {
		return true
	}
	if mode != Uninstall {
		return false
	}
	// The packages that the first run had to bring, such as git, go too.
	changes, _ := c.State.Changes(m)
	return slices.ContainsFunc(changes, func(line string) bool { return strings.HasPrefix(line, "package apt ") })
}

// Event is a piece of news from Do.
type Event struct {
	Step   int     // the place of the item in the plan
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
	busy   chan struct{} // holds a token while Do works; guards what is below items

	items  []modules.Module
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
	r.items, r.mode, r.inputs = items, mode, in
}

// Items returns the plan.
func (r *Run) Items() []modules.Module { return r.items }

// Fail notes why nothing can be started.
func (r *Run) Fail(err error) { r.err = err }

// Do runs the items one after the other; a failed one does not stop the next. It returns when all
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
	if len(r.cfg.AskSudo(r.items, r.mode)) > 0 {
		go sudo.KeepAlive(r.ctx)
	}
	for i, m := range r.items {
		if r.ctx.Err() != nil {
			return
		}
		on(Event{Step: i, Begins: true})
		res := r.step(m, func(line string) { on(Event{Step: i, Line: line}) })
		r.kept = r.kept || res.Alive
		r.results = append(r.results, res)
		on(Event{Step: i, Result: &res})
	}
}

// step runs the script of one item. It returns when the script has ended or could not be stopped.
func (r *Run) step(m modules.Module, onLine func(string)) Result {
	started := time.Now()
	var reason string
	res, err := runner.Run(r.ctx, runner.Params{
		TmpDir:  r.tmpDir,
		Script:  m.Script,
		Args:    Args(m, r.mode),
		Env:     r.env(m),
		Stdin:   r.stdin(m),
		LogDir:  r.LogDir(),
		LogName: m.ID,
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
	out := Result{Item: m, Exit: res.ExitCode, Err: err, Stopped: res.Interrupted, Alive: res.Alive, Log: res.LogFile, Duration: res.Duration}
	if !out.OK() {
		out.Reason = reason
	}

	entry := record.Entry{
		Time: started.UTC().Truncate(time.Second), Version: r.cfg.Version, ID: m.ID, Action: r.mode.String(), Exit: res.ExitCode, Log: res.LogFile,
	}
	if err := r.cfg.State.Append(entry); err != nil {
		r.historyErr = err
	}
	return out
}

// env is what a script gets from the program. Every name is always set, so that nothing comes
// through from the user's own environment.
func (r *Run) env(m modules.Module) map[string]string {
	env := map[string]string{
		"KICKSTART_ID":         m.ID,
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
	if r.stdin(m) != "" {
		env["KICKSTART_WEBHOOK"] = "-"
	}
	return env
}

// stdin hands over the webhook: sudo writes the variables it passes on into the system log.
func (r *Run) stdin(m modules.Module) string {
	if r.mode == Uninstall || r.inputs.Webhook == "" || !slices.Contains(m.Inputs, modules.InputWebhook) {
		return ""
	}
	return r.inputs.Webhook + "\n"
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

// Results returns the outcome of every item that was started.
func (r *Run) Results() []Result { return r.results }

// Err returns why nothing was started.
func (r *Run) Err() error { return r.err }

// LogDir returns the folder of the logs.
func (r *Run) LogDir() string { return filepath.Join(r.cfg.State.User, "logs") }

func (r *Run) aliveNote() string {
	return fmt.Sprintf("A script could not be stopped and may still run. Its files stay in %s. Look for it with: ps aux | grep %s", r.tmpDir, r.tmpDir)
}
