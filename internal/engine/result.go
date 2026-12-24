package engine

import (
	"fmt"
	"io"
	"slices"
	"strings"
	"time"

	"github.com/dpanic/os-kickstart/internal/modules"
)

// Exit codes of the program.
const (
	ExitFailed  = 1
	ExitUsage   = 2
	ExitRefused = 3 // also the code of a script that refuses and has changed nothing
	ExitStopped = 130
)

// Result is the outcome of a step.
type Result struct {
	Items    []modules.Module
	Exit     int    // of the script; -1 when it was stopped or did not start
	Err      error  // why the script did not start
	Stopped  bool   // the user stopped it
	Alive    bool   // it could not be stopped and may still run
	Reason   string // what the script said last, when it did not succeed
	Log      string
	Duration time.Duration
}

// OK reports whether the script did its work.
func (r Result) OK() bool { return r.Err == nil && !r.Stopped && r.Exit == 0 }

// Refused reports whether the script declined and changed nothing.
func (r Result) Refused() bool { return r.Err == nil && !r.Stopped && r.Exit == ExitRefused }

// Label returns the names of the items.
func (r Result) Label() string { return Step{Items: r.Items}.Label() }

// Status says in a few words how it went.
func (r Result) Status() string {
	switch {
	case r.OK():
		return "OK"
	case r.Err != nil:
		return "failed: " + r.Err.Error()
	case r.Alive:
		return "could not be stopped"
	case r.Stopped:
		return "stopped"
	case r.Refused():
		return "refused"
	}
	return fmt.Sprintf("failed (exit %d)", r.Exit)
}

// reasonIn returns the message of a line in which a script says why it gives up.
func reasonIn(line string) (string, bool) {
	for _, tag := range []string{"  [ERROR]", "  [SKIP]"} {
		if text, ok := strings.CutPrefix(line, tag); ok {
			return strings.TrimSpace(text), true
		}
	}
	return "", false
}

// ExitCode returns the exit code of the program. It is for after Close.
func (r *Run) ExitCode() int {
	if r.err != nil {
		return ExitFailed
	}
	some := func(is func(Result) bool) bool { return slices.ContainsFunc(r.results, is) }
	switch {
	case len(r.results) < len(r.steps) || some(func(res Result) bool { return res.Stopped }):
		return ExitStopped
	case some(func(res Result) bool { return !res.OK() && !res.Refused() }):
		return ExitFailed
	case some(Result.Refused):
		return ExitRefused
	}
	return 0
}

// Report prints the outcome of every item. It is for after Close.
func (r *Run) Report(w io.Writer) {
	if r.err != nil {
		fmt.Fprintf(w, "Nothing was started: %v\n", r.err)
		return
	}
	if len(r.steps) == 0 {
		return
	}
	for i, s := range r.steps {
		var res Result
		status, reason := "not started", ""
		if i < len(r.results) {
			res = r.results[i]
			status = res.Status()
		}
		if res.Reason != "" {
			reason = ": " + res.Reason
		}
		for _, m := range s.Items {
			fmt.Fprintf(w, "%s  %s (%s)%s\n", status, m.Label, m.ID, reason)
		}
		if res.Log != "" && !res.OK() {
			fmt.Fprintf(w, "    log: %s\n", res.Log)
		}
	}
	if r.kept {
		fmt.Fprintln(w, r.aliveNote())
	}
	if r.historyErr != nil {
		fmt.Fprintf(w, "The history could not be written: %v\n", r.historyErr)
	}
	if len(r.results) > 0 {
		fmt.Fprintf(w, "Logs: %s\n", r.LogDir())
	}
}
