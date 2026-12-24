package engine

import (
	"bytes"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/modules/modulestest"
	"github.com/dpanic/os-kickstart/v2/internal/record"
)

// machine is a place where fake scripts run: they leave marks in $M, and tmp is where they are unpacked.
type machine struct {
	t     *testing.T
	marks string
	tmp   string
	state record.State
}

func newMachine(t *testing.T) *machine {
	t.Helper()
	m := &machine{t: t, marks: t.TempDir(), tmp: t.TempDir()}
	m.state = record.State{User: filepath.Join(t.TempDir(), "kickstart"), Root: "/root-state"}
	t.Setenv("M", m.marks)
	t.Setenv("TMPDIR", m.tmp)
	return m
}

func (m *machine) mark(name string) string {
	data, _ := os.ReadFile(filepath.Join(m.marks, name))
	return strings.TrimSpace(string(data))
}

func (m *machine) waitMark(name string) string {
	m.t.Helper()
	for range 400 {
		if got := m.mark(name); got != "" {
			return got
		}
		time.Sleep(25 * time.Millisecond)
	}
	m.t.Fatalf("no mark %s", name)
	return ""
}

func (m *machine) plan(scripts map[string]string, mode Mode, in Inputs, items ...modules.Module) *Run {
	m.t.Helper()
	assets, loaded := modulestest.New(m.t, scripts, items...)
	r := New(Config{Assets: assets, Version: "9.9.9", State: m.state})
	r.Plan(loaded, mode, in)
	return r
}

// do runs everything to its end and returns the report.
func (m *machine) do(r *Run) string {
	m.t.Helper()
	r.Do(func(Event) {})
	r.Close()
	if left, _ := filepath.Glob(filepath.Join(m.tmp, "kickstart-*")); len(left) > 0 {
		m.t.Errorf("left behind: %v", left)
	}
	var out bytes.Buffer
	r.Report(&out)
	return out.String()
}

func statuses(r *Run) string {
	var all []string
	for _, res := range r.Results() {
		all = append(all, res.Status())
	}
	return strings.Join(all, ", ")
}

func TestDo_AFailureDoesNotSkipTheRest(t *testing.T) {
	m := newMachine(t)
	parts := func(id string) modules.Module { return modules.Module{ID: id, Script: "one/run.sh", Component: id} }
	r := m.plan(map[string]string{"one": `echo "$*" >>$M/calls; [ "$1" != b ]`, "two": "exit 3", "three": "echo last"},
		Update, Inputs{}, parts("a"), parts("b"), parts("c"), modules.Module{ID: "two"}, modules.Module{ID: "three"})
	report := m.do(r)
	if got := m.mark("calls"); got != "a --update\nb --update\nc --update" {
		t.Errorf("calls of the script: %q", got)
	}
	if got := statuses(r); got != "OK, failed (exit 1), OK, refused, OK" {
		t.Errorf("results: %s", got)
	}
	for _, want := range []string{"OK  Module a (a)\n", "failed (exit 1)  Module b (b)\n    log: " + r.LogDir(), "refused  Module two (two)\n", "Logs: " + r.LogDir()} {
		if !strings.Contains(report, want) {
			t.Errorf("the report lacks %q:\n%s", want, report)
		}
	}
}

func TestDo_EveryItemHasItsOwnRun(t *testing.T) {
	m := newMachine(t)
	part := func(id string) modules.Module {
		return modules.Module{ID: id, Script: "one/run.sh", Component: "plugins"}
	}
	r := m.plan(map[string]string{"one": `echo "$KICKSTART_ID $*" >>$M/calls; [ "$KICKSTART_ID" != a ]`, "x": `echo x >>$M/calls`},
		Uninstall, Inputs{}, part("a"), modules.Module{ID: "x"}, part("b"))
	report := m.do(r)
	if got := m.mark("calls"); got != "a plugins --uninstall\nx\nb plugins --uninstall" {
		t.Errorf("calls of the scripts: %q", got)
	}
	if got := statuses(r); got != "failed (exit 1), OK, OK" {
		t.Errorf("results: %s", got)
	}
	for _, want := range []string{"failed (exit 1)  Module a (a)\n", "OK  Module b (b)\n"} {
		if !strings.Contains(report, want) {
			t.Errorf("the report lacks %q:\n%s", want, report)
		}
	}
	last, err := m.state.Last()
	if err != nil || last["a"].Exit != 1 || last["b"].Exit != 0 {
		t.Errorf("history: %+v, %v", last, err)
	}
	for _, id := range []string{"a", "b"} {
		if log := last[id].Log; !strings.HasSuffix(log, "-"+id+".log") {
			t.Errorf("log of %s: %q", id, log)
		}
	}
}

func TestDo_Events(t *testing.T) {
	m := newMachine(t)
	r := m.plan(map[string]string{"one": "echo 1; echo 2", "two": "exit 1"}, Install, Inputs{}, modules.Module{ID: "one"}, modules.Module{ID: "two"})
	var got []string
	r.Do(func(e Event) {
		text := e.Line
		if e.Begins {
			text = "begins"
		} else if e.Result != nil {
			text = e.Result.Status()
		}
		got = append(got, strconv.Itoa(e.Step)+" "+text)
	})
	r.Close()
	if want := "0 begins|0 1|0 2|0 OK|1 begins|1 failed (exit 1)"; strings.Join(got, "|") != want {
		t.Errorf("got %q", got)
	}
}

const printEnv = `(env | grep ^KICKSTART_ | sort | tr '\n' ' ') >$M/$KICKSTART_ID; echo "$*" >$M/$KICKSTART_ID.args; cat >$M/$KICKSTART_ID.stdin`

func TestDo_EveryScriptGetsOnlyItsOwnInputs(t *testing.T) {
	m := newMachine(t)
	t.Setenv("KICKSTART_WEBHOOK", "from the user's shell")
	fakeSudo(t, `echo "$*" >>$M/sudo; [ "$1" = -n ] && shift; [[ "$1" == --preserve-env=* ]] && shift; exec "$@"`)
	items := []modules.Module{
		{ID: "git", Inputs: []string{modules.InputGitIdentity}},
		{ID: "usb", Inputs: []string{modules.InputWebhook}, Root: true},
		{ID: "plain"},
	}
	scripts := map[string]string{"git": printEnv, "usb": printEnv, "plain": printEnv}
	in := Inputs{Name: "Ana", Email: "a@b.c", Webhook: "https://hooks.example/T0"}
	env := func(id, dir, name, email, webhook string) string {
		return "KICKSTART_ID=" + id + " KICKSTART_STATE_DIR=" + dir + " KICKSTART_USER_EMAIL=" + email + " KICKSTART_USER_NAME=" + name + " KICKSTART_WEBHOOK=" + webhook
	}
	check := func(id, want string) {
		t.Helper()
		if got := m.mark(id); got != want {
			t.Errorf("%s got %q\nwant %q", id, got, want)
		}
	}

	r := m.plan(scripts, Install, in, items...)
	report := m.do(r)
	check("git", env("git", m.state.User, "Ana", "a@b.c", ""))
	// sudo writes the values of the variables that it passes on into the system log.
	check("usb", env("usb", "/root-state", "", "", "-"))
	check("usb.stdin", in.Webhook)
	check("git.stdin", "")
	check("plain", env("plain", m.state.User, "", "", ""))
	check("sudo", "-n --preserve-env=KICKSTART_ID,KICKSTART_STATE_DIR,KICKSTART_USER_EMAIL,KICKSTART_USER_NAME,KICKSTART_WEBHOOK bash "+
		filepath.Join(r.tmpDir, "modules/usb/run.sh"))

	history, _ := os.ReadFile(filepath.Join(m.state.User, "history.jsonl"))
	for _, secret := range []string{in.Name, in.Email, in.Webhook} {
		if strings.Contains(report+string(history)+m.mark("sudo")+m.mark("usb.args"), secret) {
			t.Errorf("%s is in the report, the history or on a command line", secret)
		}
	}

	m.do(m.plan(scripts, Uninstall, in, items...))
	check("usb", env("usb", "/root-state", "", "", ""))
	check("usb.stdin", "")
	check("usb.args", "--uninstall")
	check("git", env("git", m.state.User, "", "", ""))
}

// fakeSudo puts a sudo in front of the real one.
func fakeSudo(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sudo"), []byte("#!/bin/bash\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
}

func TestDo_WritesTheHistory(t *testing.T) {
	m := newMachine(t)
	before := time.Now().Add(-time.Second)
	m.do(m.plan(map[string]string{"one": "exit 7"}, Update, Inputs{}, modules.Module{ID: "one"}))
	last, err := m.state.Last()
	if err != nil {
		t.Fatal(err)
	}
	e := last["one"]
	if e.Version != "9.9.9" || e.ID != "one" || e.Action != "update" || e.Exit != 7 || e.Time.Before(before) || e.Time.After(time.Now()) {
		t.Errorf("entry %+v", e)
	}
	if _, err := os.Stat(e.Log); err != nil || filepath.Dir(e.Log) != filepath.Join(m.state.User, "logs") {
		t.Errorf("log %q: %v", e.Log, err)
	}
	for path, want := range map[string]fs.FileMode{m.state.User: 0o700, filepath.Join(m.state.User, "history.jsonl"): 0o600} {
		if info, err := os.Stat(path); err != nil || info.Mode().Perm() != want {
			t.Errorf("%s: %v, %v", path, info.Mode(), err)
		}
	}
}

func TestDo_SaysWhenTheHistoryIsNotWritten(t *testing.T) {
	m := newMachine(t)
	if err := os.MkdirAll(filepath.Join(m.state.User, "history.jsonl"), 0o700); err != nil {
		t.Fatal(err)
	}
	r := m.plan(nil, Install, Inputs{}, modules.Module{ID: "one"})
	if report := m.do(r); !strings.Contains(report, "The history could not be written") || r.ExitCode() != 0 {
		t.Errorf("exit code %d, report:\n%s", r.ExitCode(), report)
	}
}

func TestReason(t *testing.T) {
	m := newMachine(t)
	for script, want := range map[string]string{
		`echo -e "  \033[0;31m[ERROR]\033[0m no key" >&2; echo bye; exit 3`: "no key",
		`echo "  [ERROR] first"; echo "  [SKIP] second"; exit 1`:            "second",
		`echo "[ERROR] not at its place"; exit 1`:                           "",
		`echo "  [SKIP] already installed"`:                                 "",
	} {
		r := m.plan(map[string]string{"one": script}, Install, Inputs{}, modules.Module{ID: "one"})
		report := m.do(r)
		if got := r.Results()[0].Reason; got != want {
			t.Errorf("%s: reason %q, want %q", script, got, want)
		}
		if want != "" && !strings.Contains(report, "Module one (one): "+want+"\n") {
			t.Errorf("the report does not say why:\n%s", report)
		}
	}
}

func TestExitCode(t *testing.T) {
	t.Parallel()
	ok, refused, failed, stopped := Result{}, Result{Exit: ExitRefused}, Result{Exit: 1}, Result{Exit: -1, Stopped: true}
	notStarted := Result{Exit: -1, Err: errors.New("x")}
	for name, tc := range map[string]struct {
		items   int
		results []Result
		err     error
		want    int
	}{
		"nothing to do":         {0, nil, nil, 0},
		"all fine":              {2, []Result{ok, ok}, nil, 0},
		"one refused":           {2, []Result{refused, ok}, nil, ExitRefused},
		"one failed":            {3, []Result{refused, failed, ok}, nil, ExitFailed},
		"failed before refused": {2, []Result{failed, refused}, nil, ExitFailed},
		"one did not start":     {2, []Result{notStarted, ok}, nil, ExitFailed},
		"stopped":               {2, []Result{failed, stopped}, nil, ExitStopped},
		"stopped in between":    {2, []Result{ok}, nil, ExitStopped},
		"nothing was started":   {2, nil, errors.New("x"), ExitFailed},
	} {
		r := New(Config{})
		r.items, r.results, r.err = make([]modules.Module, tc.items), tc.results, tc.err
		if got := r.ExitCode(); got != tc.want {
			t.Errorf("%s: %d, want %d", name, got, tc.want)
		}
	}
}

// Close is all that a UI has left to do when it ends in the middle of a run.
func TestRun_CloseStopsTheScriptAndWaits(t *testing.T) {
	m := newMachine(t)
	r := m.plan(map[string]string{"one": `trap 'sleep 0.3; [ -e "$0" ] && echo yes >$M/file; exit 1' TERM
echo $$ >$M/pid
while :; do sleep 0.05; done`, "two": "echo ran >$M/two"}, Install, Inputs{}, modules.Module{ID: "one"}, modules.Module{ID: "two"})
	done := make(chan struct{})
	go func() { defer close(done); r.Do(func(Event) {}) }()
	pid, _ := strconv.Atoi(m.waitMark("pid"))
	r.Close()
	if !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
		t.Error("the script still runs")
	}
	if m.mark("file") != "yes" {
		t.Error("the files were gone before the script ended")
	}
	<-done
	if m.mark("two") != "" {
		t.Error("the next script started after the stop")
	}
	if left, _ := filepath.Glob(filepath.Join(m.tmp, "*")); len(left) > 0 {
		t.Errorf("left behind: %v", left)
	}
	var report bytes.Buffer
	r.Report(&report)
	if r.ExitCode() != ExitStopped || !strings.Contains(report.String(), "stopped  Module one (one)\n") || !strings.Contains(report.String(), "not started  Module two (two)\n") {
		t.Errorf("exit code %d, report:\n%s", r.ExitCode(), report.String())
	}
	if last, _ := m.state.Last(); last["one"].Exit != -1 || last["two"].ID != "" {
		t.Errorf("history: %+v", last)
	}
}

func TestRun_NothingStartsAfterClose(t *testing.T) {
	m := newMachine(t)
	r := m.plan(map[string]string{"one": "echo ran >$M/one"}, Install, Inputs{}, modules.Module{ID: "one"})
	r.Close()
	r.Do(func(Event) { t.Error("an event") })
	if left, _ := filepath.Glob(filepath.Join(m.tmp, "*")); len(left) > 0 || m.mark("one") != "" {
		t.Errorf("unpacked %v, ran %q", left, m.mark("one"))
	}
	if r.ExitCode() != ExitStopped {
		t.Errorf("exit code %d", r.ExitCode())
	}
}

func TestAliveScriptKeepsItsFiles(t *testing.T) {
	m := newMachine(t)
	r := m.plan(nil, Install, Inputs{}, modules.Module{ID: "one"})
	r.Do(func(Event) {})
	r.kept = true
	r.Close()
	if _, err := os.Stat(r.tmpDir); err != nil {
		t.Error("a script that may still run lost its files")
	}
	var report bytes.Buffer
	r.Report(&report)
	if !strings.Contains(report.String(), "may still run. Its files stay in "+r.tmpDir) {
		t.Errorf("report:\n%s", report.String())
	}
}

func TestAsksSudo_UninstallTakesBackPackages(t *testing.T) {
	m := newMachine(t)
	fnm := modules.Module{ID: "shell-fnm", OS: "all", SudoUnlessFound: []string{"unzip"}}
	cfg := Config{State: m.state}
	items := filepath.Join(m.state.User, "items")
	if err := os.MkdirAll(items, 0o700); err != nil {
		t.Fatal(err)
	}
	for record, want := range map[string]bool{"file\t/home/a/.bashrc\t-\n": false, "file\t/x\t-\npackage\tapt\tunzip\n": true} {
		if err := os.WriteFile(filepath.Join(items, fnm.ID), []byte(record), 0o600); err != nil {
			t.Fatal(err)
		}
		if got := cfg.AsksSudo(fnm, Uninstall); got != want {
			t.Errorf("with the record %q: %v", record, got)
		}
	}
}
