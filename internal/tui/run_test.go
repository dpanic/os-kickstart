package tui

import (
	"bytes"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"testing/fstest"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/dpanic/os-kickstart/internal/modules"
)

const (
	keyDown  = "\x1b[B"
	keyCtrlC = "\x03"
)

// session is the whole program with fake scripts, driven through its real input and output.
type session struct {
	t      *testing.T
	dir    string // the scripts leave marks here, as $M
	tmp    string // where the program extracts the scripts
	screen string // everything drawn so far
	keys   io.WriteCloser
	code   chan int
	report bytes.Buffer // read only after wait
	breaks bool         // closing keys is an error for the program, as when a terminal goes away
}

type brokenAtEnd struct{ r io.Reader }

func (b brokenAtEnd) Read(p []byte) (int, error) {
	n, err := b.r.Read(p)
	if err == io.EOF {
		err = syscall.EIO
	}
	return n, err
}

// startSession runs the program with one module per script. Extra changes the modules first.
func startSession(t *testing.T, scripts map[string]string, extra func(*modules.Module)) *session {
	t.Helper()
	s, cfg := newSession(t, scripts, extra)
	return s.start(cfg)
}

func newSession(t *testing.T, scripts map[string]string, extra func(*modules.Module)) (*session, Config) {
	t.Helper()
	s := &session{t: t, dir: t.TempDir(), tmp: t.TempDir(), code: make(chan int, 1)}
	t.Setenv("M", s.dir)
	t.Setenv("TMPDIR", s.tmp)
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	t.Chdir(t.TempDir())

	assets := fstest.MapFS{}
	var mods []modules.Module
	for _, name := range []string{"one", "two", "three"} {
		body, ok := scripts[name]
		if !ok {
			continue
		}
		assets["modules/"+name+"/run.sh"] = &fstest.MapFile{Data: []byte("#!/bin/bash\n" + body)}
		m := modules.Module{ID: name, Script: name + "/run.sh", Label: "Module " + name, Category: "optimization", OS: "all"}
		if extra != nil {
			extra(&m)
		}
		mods = append(mods, m)
	}
	return s, Config{Assets: assets, modules: mods}
}

func (s *session) start(cfg Config) *session {
	s.t.Helper()
	out, err := os.Create(filepath.Join(s.t.TempDir(), "screen"))
	if err != nil {
		s.t.Fatal(err)
	}
	s.screen = out.Name()
	in, keys, err := os.Pipe() // a real file like a terminal, because sudo gets it too
	if err != nil {
		s.t.Fatal(err)
	}
	s.keys = keys
	input := io.Reader(in)
	if s.breaks {
		input = brokenAtEnd{in}
	}
	go func() {
		s.code <- Run(cfg, &s.report, tea.WithInput(input), tea.WithOutput(out))
		out.Close()
	}()
	s.t.Cleanup(func() { keys.Close(); in.Close() })
	return s
}

func (s *session) until(what string, ok func() bool) {
	s.t.Helper()
	for range 400 {
		if ok() {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	screen, _ := os.ReadFile(s.screen)
	s.t.Fatalf("timed out waiting for %s; the screen so far:\n%s", what, screen)
}

func (s *session) see(text string) {
	s.t.Helper()
	s.until(strconv.Quote(text), func() bool {
		data, _ := os.ReadFile(s.screen)
		return strings.Contains(string(data), text)
	})
}

func (s *session) press(keys string) {
	s.t.Helper()
	if _, err := s.keys.Write([]byte(keys)); err != nil {
		s.t.Fatal(err)
	}
}

func (s *session) mark(name string) string {
	data, _ := os.ReadFile(filepath.Join(s.dir, name))
	return strings.TrimSpace(string(data))
}

func (s *session) waitMark(name string) string {
	s.t.Helper()
	s.until("mark "+name, func() bool { return s.mark(name) != "" })
	return s.mark(name)
}

// pickAll goes from the menu to the start of a run of every module, in install mode.
func (s *session) pickAll() {
	s.t.Helper()
	s.see("Module one")
	s.press(keyDown)
	s.press("\x01")
	s.press("\r")
	s.see("Select mode")
	s.press("\r")
	s.see("y/enter confirm")
	s.press("\r")
}

// wait returns the exit code and checks that no extracted file is left.
func (s *session) wait() int {
	s.t.Helper()
	select {
	case code := <-s.code:
		if left, _ := filepath.Glob(filepath.Join(s.tmp, "kickstart-*")); len(left) > 0 {
			s.t.Errorf("left behind: %v", left)
		}
		return code
	case <-time.After(30 * time.Second):
		s.t.Fatal("the program did not end")
		return 0
	}
}

func (s *session) reported(texts ...string) {
	s.t.Helper()
	for _, text := range texts {
		if !strings.Contains(s.report.String(), text) {
			s.t.Errorf("the terminal does not show %q:\n%s", text, s.report.String())
		}
	}
}

func TestRun_Results(t *testing.T) {
	s := startSession(t, map[string]string{"one": "echo fine", "two": "exit 7", "three": "echo $$ >$M/three"}, nil)
	s.pickAll()
	s.see("2 succeeded, 1 failed")
	s.press("q")
	if code := s.wait(); code != exitFailed {
		t.Errorf("exit code %d, want %d", code, exitFailed)
	}
	cwd, _ := os.Getwd()
	s.reported("OK  one/run.sh (Module one)", "failed (exit 7)  two/run.sh (Module two)", "OK  three/run.sh", "Logs: "+filepath.Join(cwd, "logs"))
	if s.mark("three") == "" {
		t.Error("a failed script must not stop the next one")
	}
}

func TestRun_Success(t *testing.T) {
	s := startSession(t, map[string]string{"one": "echo fine"}, nil)
	s.pickAll()
	s.see("1 succeeded")
	s.press("q")
	if code := s.wait(); code != 0 {
		t.Errorf("exit code %d, want 0", code)
	}
}

func TestRun_QuitWithoutARun(t *testing.T) {
	s := startSession(t, map[string]string{"one": "true"}, nil)
	s.see("Module one")
	s.press("q")
	if code := s.wait(); code != 0 || s.report.Len() > 0 {
		t.Errorf("exit code %d, report %q", code, s.report.String())
	}
}

// The script ends only a moment after it was asked to, and notes whether its own file was still there.
const slowToStop = `trap 'sleep 0.3; if [ -e "$0" ]; then echo yes; else echo no; fi >$M/file; exit 1' TERM
echo $$ >$M/pid
while :; do sleep 0.05; done`

func TestRun_StopsTheScriptFirst(t *testing.T) {
	signalSelf := func(sig syscall.Signal) func(*session) {
		return func(*session) { _ = syscall.Kill(os.Getpid(), sig) }
	}
	for name, stop := range map[string]func(*session){
		"ctrl+c":          func(s *session) { s.press(keyCtrlC) },
		"ctrl+c repeated": func(s *session) { s.press(keyCtrlC); s.see("Stopping"); s.press(keyCtrlC) },
		"SIGINT":          signalSelf(syscall.SIGINT),
		"SIGTERM":         signalSelf(syscall.SIGTERM),
		"SIGHUP":          signalSelf(syscall.SIGHUP),
		"closed terminal": func(s *session) { s.keys.Close() },
	} {
		t.Run(name, func(t *testing.T) {
			s, cfg := newSession(t, map[string]string{"one": slowToStop, "two": "echo $$ >$M/two"}, nil)
			s.breaks = name == "closed terminal"
			s.start(cfg).pickAll()
			pid, _ := strconv.Atoi(s.waitMark("pid"))
			stop(s)
			code := s.wait()
			if code != exitInterrupted {
				t.Errorf("exit code %d, want %d", code, exitInterrupted)
			}
			if !errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
				t.Error("the script still runs")
			}
			if got := s.mark("file"); got != "yes" {
				t.Errorf("the script's file was there until its end: %q", got)
			}
			if s.mark("two") != "" {
				t.Error("the next script started after the stop")
			}
			s.reported("stopped  one/run.sh", "not started  two/run.sh")
		})
	}
}

func TestRun_NamesTheModulesOfAFailedScript(t *testing.T) {
	s := startSession(t, map[string]string{"one": "echo \"$@\" >$M/args; exit 1", "two": "true"}, func(m *modules.Module) {
		m.Script, m.Components = "one/run.sh", []string{m.ID}
	})
	s.pickAll()
	s.see("modules: Module one, Module two")
	s.press("q")
	s.wait()
	s.reported("one/run.sh (Module one, Module two)")
	if got := s.mark("args"); got != "one two" {
		t.Errorf("arguments %q", got)
	}
}

func TestRun_UninstallNeedsNoWebhook(t *testing.T) {
	s := &session{t: t, dir: t.TempDir(), tmp: t.TempDir(), code: make(chan int, 1)}
	t.Setenv("M", s.dir)
	t.Setenv("TMPDIR", s.tmp)
	t.Chdir(t.TempDir())
	fakeSudo(t, `[ "$1" = -n ] && shift; exec "$@"`)
	assets := fstest.MapFS{}
	var mods []modules.Module
	for _, m := range modules.AllModules() {
		if modules.NeedsWebhook([]modules.Module{m}) {
			mods = append(mods, m)
			assets["modules/"+m.Script] = &fstest.MapFile{Data: []byte("#!/bin/bash\necho \"args:$*\" >$M/" + m.ID)}
		}
	}
	s.start(Config{Assets: assets, modules: mods})
	s.see("AppArmor Setup")
	s.press(keyDown)
	s.press("\x01\r")
	s.see("Select mode")
	s.press(keyDown)
	s.press(keyDown)
	s.press("\r")
	s.see("Run 3 module(s) in uninstall mode?")
	s.see("AppArmor Setup, AppArmor Monitor, USB Monitor")
	s.press("\r")
	s.see("3 succeeded")
	s.press("q")
	if code := s.wait(); code != 0 {
		t.Errorf("exit code %d", code)
	}
	for _, m := range mods {
		if got := s.mark(m.ID); got != "args:--uninstall" {
			t.Errorf("%s ran with %q", m.ID, got)
		}
	}
}

// fakeSudo puts a sudo in front of the real one. $M is the folder for marks.
func fakeSudo(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sudo"), []byte("#!/bin/bash\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
}

func TestRun_Sudo(t *testing.T) {
	const run = "echo ran >$M/ran"
	callsSudo := func(m *modules.Module) { m.CallsSudo = "all" }

	t.Run("asked before the run, not before the menu", func(t *testing.T) {
		fakeSudo(t, `echo "$*" >>$M/sudo; [ "$1" = -v ] && touch $M/primed; [ -e $M/primed ]`)
		s := startSession(t, map[string]string{"one": run}, callsSudo)
		s.see("Module one")
		if got := s.mark("sudo"); got != "" {
			t.Errorf("sudo was called before anything was picked: %q", got)
		}
		s.pickAll()
		s.see("1 succeeded")
		s.press("q")
		s.wait()
		if got := s.mark("sudo"); got != "-n true\n-v\n-n true" {
			t.Errorf("calls of sudo: %q", got)
		}
	})

	t.Run("not asked when nothing needs it", func(t *testing.T) {
		fakeSudo(t, `echo "$*" >>$M/sudo`)
		s := startSession(t, map[string]string{"one": run}, nil)
		s.pickAll()
		s.see("1 succeeded")
		s.press("q")
		s.wait()
		if got := s.mark("sudo"); got != "" {
			t.Errorf("calls of sudo: %q", got)
		}
	})

	t.Run("refused", func(t *testing.T) {
		fakeSudo(t, `exit 1`)
		s := startSession(t, map[string]string{"one": run}, callsSudo)
		s.pickAll()
		s.see("Nothing was started")
		s.press("q")
		if code := s.wait(); code != exitFailed {
			t.Errorf("exit code %d", code)
		}
		s.reported("Nothing was started", "sudo -v", "These modules need it: Module one")
		if s.mark("ran") != "" {
			t.Error("the script started without sudo")
		}
	})
}

func TestRun_ReadOnlyDirectory(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root can write everywhere")
	}
	s := startSession(t, map[string]string{"one": "echo ran"}, nil)
	cwd, _ := os.Getwd()
	if err := os.Chmod(cwd, 0o555); err != nil {
		t.Fatal(err)
	}
	s.pickAll()
	s.see("1 succeeded")
	s.press("q")
	if code := s.wait(); code != 0 {
		t.Errorf("exit code %d", code)
	}
	s.reported("Logs: " + filepath.Join(os.Getenv("XDG_STATE_HOME"), "kickstart", "logs"))
}

// update feeds a message to the model and then whatever its commands return, until nothing is left.
func update(t *testing.T, m Model, msg tea.Msg) Model {
	t.Helper()
	next, cmd := m.Update(msg)
	m = next.(Model)
	if cmd != nil {
		if follow := cmd(); follow != nil {
			return update(t, m, follow)
		}
	}
	return m
}

func TestModel_ConfirmShowsTheChosenMode(t *testing.T) {
	t.Parallel()
	for i, want := range []string{"install", "update", "uninstall"} {
		m := New(Config{modules: []modules.Module{{ID: "x", Label: "Module x"}}})
		m.selectedModules = m.config.modules
		m.screen = screenMode
		m.mode.cursor = i
		if view := update(t, m, key("enter")).View(); !strings.Contains(view, "in "+want+" mode?") || !strings.Contains(view, "Module x") {
			t.Errorf("%s was chosen, the screen says:\n%s", want, view)
		}
	}
}

func TestModel_TwoEntersStartOneRun(t *testing.T) {
	t.Parallel()
	m := New(Config{})
	m, _ = func() (Model, tea.Cmd) {
		next, cmd := m.askToConfirm()
		return next.(Model), cmd
	}()
	a, first := m.Update(key("enter"))
	_, second := a.Update(key("enter"))
	if first == nil || second != nil {
		t.Errorf("commands of the two presses: %v, %v", first != nil, second != nil)
	}
}

type badFS struct{}

func (badFS) Open(string) (fs.File, error) { return nil, fs.ErrPermission }

func TestModel_EarlyErrorIsOnTheScreen(t *testing.T) {
	t.Chdir(t.TempDir())
	m := New(Config{Assets: badFS{}})
	m.selectedModules = []modules.Module{{ID: "x", Script: "x/run.sh", Label: "Module x"}}
	m = update(t, m, confirmMsg{})
	if view := m.View(); !strings.Contains(view, "Nothing was started") || !strings.Contains(view, fs.ErrPermission.Error()) {
		t.Errorf("the reason is missing:\n%s", view)
	}
	if got := m.job.exitCode(); got != exitFailed {
		t.Errorf("exit code %d", got)
	}
}

func TestSummary_NothingRunIsNotSuccess(t *testing.T) {
	t.Parallel()
	if view := (summaryModel{}).View(); strings.Contains(view, "succeeded") || !strings.Contains(view, "Nothing was run") {
		t.Errorf("view:\n%s", view)
	}
}

func TestTruncate_CutsCharactersNotBytes(t *testing.T) {
	t.Parallel()
	if got, want := truncate(strings.Repeat("š", 100), 80), strings.Repeat("š", 77)+"..."; got != want {
		t.Errorf("got %q", got)
	}
	if got := truncate(strings.Repeat("š", 80), 80); got != strings.Repeat("š", 80) {
		t.Errorf("a line that fits was cut: %q", got)
	}
}

func TestNew_OffersOnlyWhatRunsHere(t *testing.T) {
	t.Parallel()
	if got, want := len(New(Config{}).menu.allMods), len(modules.ForMachine(runtime.GOOS, runtime.GOARCH)); got != want {
		t.Errorf("%d modules on the menu, want %d", got, want)
	}
}
