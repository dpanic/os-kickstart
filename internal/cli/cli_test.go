package cli

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/modules/modulestest"
	"github.com/dpanic/os-kickstart/v2/internal/record"
)

const secret = "https://hooks.example.com/services/s3cr3t"

// machine is a home without git settings, a sudo that needs no password, and fake scripts that
// leave marks in $M.
type machine struct {
	t     *testing.T
	marks string
	tmp   string
	cfg   Config
	out   bytes.Buffer
	err   bytes.Buffer
}

func newMachine(t *testing.T, scripts map[string]string, items ...modules.Module) *machine {
	t.Helper()
	m := &machine{t: t, marks: t.TempDir(), tmp: t.TempDir()}
	home, bin := t.TempDir(), t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, ".config"))
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(home, ".gitconfig"))
	t.Setenv("M", m.marks)
	t.Setenv("TMPDIR", m.tmp)
	for _, name := range []string{"KICKSTART_WEBHOOK", "KICKSTART_USER_NAME", "KICKSTART_USER_EMAIL"} {
		t.Setenv(name, "")
	}
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	m.sudo(bin, `echo "$*" >>$M/sudo; while [ "${1#-}" != "$1" ]; do shift; done; [ $# = 0 ] || exec "$@"`)

	assets, loaded := modulestest.New(t, scripts, items...)
	m.cfg = Config{
		Engine:  engine.Config{Assets: assets, Version: "9.9.9", State: record.State{User: filepath.Join(home, "state"), Root: filepath.Join(home, "root")}},
		Modules: loaded, Commit: "abc", OS: "linux", Arch: "amd64", In: strings.NewReader(""),
	}
	return m
}

func (m *machine) sudo(bin, body string) {
	m.t.Helper()
	if err := os.WriteFile(filepath.Join(bin, "sudo"), []byte("#!/bin/bash\n"+body+"\n"), 0o755); err != nil {
		m.t.Fatal(err)
	}
}

// kickstart runs the command line and checks its exit code.
func (m *machine) kickstart(want int, args ...string) string {
	m.t.Helper()
	m.out.Reset()
	m.err.Reset()
	m.cfg.Out, m.cfg.Err = &m.out, &m.err
	if got := Run(m.cfg, args); got != want {
		m.t.Errorf("kickstart %s: exit %d, want %d\n%s%s", strings.Join(args, " "), got, want, &m.out, &m.err)
	}
	if strings.Contains(m.out.String()+m.err.String(), secret) {
		m.t.Errorf("kickstart %s shows the webhook", strings.Join(args, " "))
	}
	if strings.Contains(m.out.String(), "\x1b") {
		m.t.Errorf("escape codes in the output: %q", &m.out)
	}
	if left, _ := filepath.Glob(filepath.Join(m.tmp, "kickstart-*")); len(left) > 0 {
		m.t.Errorf("left behind: %v", left)
	}
	return m.out.String() + m.err.String()
}

// answers gives the command a user who types this.
func (m *machine) answers(text string) {
	m.cfg.Terminal, m.cfg.In = true, strings.NewReader(text)
}

func (m *machine) mark(name string) string {
	data, _ := os.ReadFile(filepath.Join(m.marks, name))
	return strings.TrimSpace(string(data))
}

func (m *machine) file(name, content string) string {
	m.t.Helper()
	path := filepath.Join(m.t.TempDir(), name)
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		m.t.Fatal(err)
	}
	return path
}

func contains(t *testing.T, text string, wants ...string) {
	t.Helper()
	for _, want := range wants {
		if !strings.Contains(text, want) {
			t.Errorf("no %q in:\n%s", want, text)
		}
	}
}

func three() []modules.Module {
	return []modules.Module{{ID: "one"}, {ID: "two"}, {ID: "mac-only", OS: "darwin"}}
}

func TestExitCodes(t *testing.T) {
	m := newMachine(t, map[string]string{"good": "echo hello", "bad": "echo '  [ERROR] no disk'; exit 1", "refuses": "echo '  [SKIP] a container'; exit 3"},
		modules.Module{ID: "good"}, modules.Module{ID: "bad"}, modules.Module{ID: "refuses"})
	contains(t, m.kickstart(0, "run", "good", "--yes"), "[1/1] Module good\nhello\nOK\n", "OK  Module good (good)")
	contains(t, m.kickstart(3, "run", "--yes", "refuses", "good"), "refused  Module refuses (refuses): a container")
	contains(t, m.kickstart(1, "run", "refuses", "--yes", "bad", "good"), "failed (exit 1)  Module bad (bad): no disk", "    log: ")
	contains(t, m.kickstart(0, "--version"), "kickstart 9.9.9 (abc)\n")
	for _, args := range [][]string{{"help"}, {"--help"}, {"-h"}, {"run", "--help"}, {"status", "-h"}} {
		contains(t, m.kickstart(0, args...), "kickstart uninstall <item...>")
	}
	for _, tt := range []struct {
		want string
		args []string
	}{
		{`unknown command "instal"`, []string{"instal"}},
		{`Did you mean status?`, []string{"statsu"}},
		{"nothing to update", []string{"update", "--yes"}},
		{"-force", []string{"run", "good", "--force"}},
		{"-yes", []string{"list", "--yes"}},
		{"list takes no items", []string{"list", "good"}},
		{"export takes no items", []string{"export", "good"}},
		{"-yes", []string{"export", "--yes"}},
		{"no such file", []string{"run", "--yes", "--profile", "/nowhere"}},
	} {
		contains(t, m.kickstart(2, tt.args...), tt.want, "See: kickstart help")
	}
}

func TestPick_NothingRunsWhenOneItemIsWrong(t *testing.T) {
	m := newMachine(t, map[string]string{"one": "touch $M/ran"}, three()...)
	contains(t, m.kickstart(2, "run", "one", "twoo", "mac-only", "--yes"), `unknown item "twoo". Did you mean two?`, "mac-only is not available on linux/amd64")
	contains(t, m.kickstart(2, "status", "on"), `unknown item "on". Did you mean one?`)
	if _, err := os.Stat(filepath.Join(m.marks, "ran")); err == nil {
		t.Error("a script ran")
	}
}

func TestDidYouMean(t *testing.T) {
	ids := []string{"shell-fzf", "shell-zsh", "docker", "neovim", "kernel-sysctl", "kernel-limits"}
	for word, want := range map[string]string{
		"fzf": "shell-fzf", "dcoker": "docker", "Docker": "docker", "neovin": "neovim", "kernel": "kernel-sysctl, kernel-limits", "firefox": "", "": "",
	} {
		if want != "" {
			want = ". Did you mean " + want + "?"
		}
		if got := didYouMean(word, ids); got != want {
			t.Errorf("%q: %q, want %q", word, got, want)
		}
	}
}

func TestAct_WithoutYesAndTerminalNothingRuns(t *testing.T) {
	m := newMachine(t, map[string]string{"one": "touch $M/ran"}, three()...)
	contains(t, m.kickstart(2, "run", "one"), "add --yes")
	for _, answer := range []string{"n\n", "\n", "yikes\n", ""} {
		m.answers(answer)
		contains(t, m.kickstart(130, "uninstall", "one"), "kickstart will uninstall 1 item:", "modules/one/run.sh --uninstall", "nothing was changed")
	}
	if left, _ := os.ReadDir(m.marks); len(left) > 0 {
		t.Errorf("something ran: %v", left)
	}
	m.answers("y\n")
	contains(t, m.kickstart(0, "run", "one"), "Continue? [y/N]")
	if _, err := os.Stat(filepath.Join(m.marks, "ran")); err != nil {
		t.Error("the script did not run after a yes")
	}
}

func TestDryRun(t *testing.T) {
	plugins := func(id string) modules.Module {
		return modules.Module{ID: id, Script: "shell/run.sh", Component: "plugins", Sudo: "linux"}
	}
	m := newMachine(t, map[string]string{"shell": "touch $M/ran", "alarm": "touch $M/ran"}, plugins("first"), plugins("second"), modules.Module{ID: "plain"},
		modules.Module{ID: "alarm", Root: true, Inputs: []string{modules.InputWebhook}})
	if err := os.MkdirAll(filepath.Join(m.cfg.Engine.State.Root, "items"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(m.cfg.Engine.State.Root, "items", "alarm"), []byte("file\t/etc/alarm\nunit\talarm.timer\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	out := m.kickstart(0, "run", "--dry-run", "second", "plain", "alarm")
	contains(t, out, "Nothing is changed.",
		"modules/shell/run.sh plugins\n", "sudo     yes, for some of its commands\n",
		"modules/plain/run.sh\n", "sudo     no\n    record   none\n",
		"the whole script runs as root\n", "needs    the address of a Slack webhook", "2 changes\n", "file /etc/alarm\n", "unit alarm.timer\n")
	contains(t, m.kickstart(0, "update", "--dry-run", "second"), "modules/shell/run.sh plugins --update\n")
	if left, _ := os.ReadDir(m.marks); len(left) > 0 {
		t.Errorf("something ran: %v", left)
	}
	if _, err := os.Stat(m.cfg.Engine.State.User); err == nil {
		t.Error("a dry run wrote to the state folder")
	}
}

func TestProfile_CanBeRepeated(t *testing.T) {
	m := newMachine(t, map[string]string{
		"git": `echo "$KICKSTART_USER_NAME, $KICKSTART_USER_EMAIL" >>$M/git`, "one": `echo one >>$M/one`,
	}, modules.Module{ID: "one"}, modules.Module{ID: "git", Inputs: []string{modules.InputGitIdentity}})
	profile := m.file("profile", "# my laptop\n\ngit\none # twice is once\none\ngit.name = Ada = Lovelace #1\ngit.email=ada#1@example.com\r\n")
	for range 2 {
		out := m.kickstart(0, "run", "--profile", profile, "--yes", "one")
		contains(t, out, "[1/2] Module one", "[2/2] Module git")
	}
	if got := m.mark("git"); got != "Ada = Lovelace, ada#1@example.com\nAda = Lovelace, ada#1@example.com" {
		t.Errorf("the script got %q", got)
	}
	if got := m.mark("one"); got != "one\none" {
		t.Errorf("one ran: %q", got)
	}
}

func TestProfile_Mistakes(t *testing.T) {
	m := newMachine(t, nil, three()...)
	for text, want := range map[string]string{
		"one\ntwoo\n":                 `profile:2: unknown item "twoo". Did you mean two?`,
		"one\nwebhook = " + secret:    `profile:2: unknown setting "webhook"`,
		"git.name =\n":                "profile:1: git.name has no value",
		"mac-only":                    "profile:1: mac-only is not available",
		"# nothing\n":                 "nothing to install",
		"KICKSTART_WEBHOOK=" + secret: `unknown setting "KICKSTART_WEBHOOK"`,
		"one two\n":                   `unknown item "one two"`,
	} {
		contains(t, m.kickstart(2, "run", "--yes", "--profile", m.file("profile", text)), want)
	}
}

func TestInputs(t *testing.T) {
	items := []modules.Module{{ID: "git", Inputs: []string{modules.InputGitIdentity}}, {ID: "alarm", Root: true, Inputs: []string{modules.InputWebhook}}}
	scripts := map[string]string{
		"git": `echo "$KICKSTART_USER_NAME, $KICKSTART_USER_EMAIL" >$M/git`, "alarm": `echo "$KICKSTART_WEBHOOK" >$M/alarm`,
	}
	t.Run("missing", func(t *testing.T) {
		m := newMachine(t, scripts, items...)
		contains(t, m.kickstart(2, "run", "--yes", "git"), "git.email in a profile")
		contains(t, m.kickstart(2, "run", "--yes", "alarm"), "KICKSTART_WEBHOOK")
		m.answers("\n")
		contains(t, m.kickstart(2, "run", "alarm"), "KICKSTART_WEBHOOK")
		// These work with what the first run has stored.
		m.kickstart(0, "update", "--yes", "git", "alarm")
		m.kickstart(0, "uninstall", "--yes", "git", "alarm")
	})
	t.Run("from the environment", func(t *testing.T) {
		m := newMachine(t, scripts, items...)
		t.Setenv("KICKSTART_WEBHOOK", secret)
		t.Setenv("KICKSTART_USER_NAME", "Ada")
		t.Setenv("KICKSTART_USER_EMAIL", "ada@example.com")
		m.kickstart(0, "run", "--yes", "git", "alarm")
		if m.mark("alarm") != secret || m.mark("git") != "Ada, ada@example.com" {
			t.Errorf("the scripts got %q and %q", m.mark("alarm"), m.mark("git"))
		}
		if strings.Contains(m.mark("sudo"), secret) {
			t.Error("the webhook is on a command line")
		}
	})
	t.Run("from git", func(t *testing.T) {
		m := newMachine(t, scripts, items...)
		if err := os.WriteFile(os.Getenv("GIT_CONFIG_GLOBAL"), []byte("[user]\n\tname = Grace\n\temail = grace@example.com\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		m.kickstart(0, "run", "--yes", "git")
		if got := m.mark("git"); got != "Grace, grace@example.com" {
			t.Errorf("the script got %q", got)
		}
	})
	t.Run("typed", func(t *testing.T) {
		m := newMachine(t, scripts, items...)
		m.answers("Ada\nada@example.com\n" + secret + "\ny\n")
		m.kickstart(0, "run", "git", "alarm")
		if m.mark("alarm") != secret || m.mark("git") != "Ada, ada@example.com" {
			t.Errorf("the scripts got %q and %q", m.mark("alarm"), m.mark("git"))
		}
	})
}

func TestAct_SudoIsAskedBeforeAnythingStarts(t *testing.T) {
	m := newMachine(t, map[string]string{"one": "touch $M/one", "two": "touch $M/two"}, modules.Module{ID: "one"}, modules.Module{ID: "two", Root: true})
	bin := t.TempDir()
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	m.sudo(bin, "exit 1")
	contains(t, m.kickstart(1, "run", "--yes", "one", "two"), "Nothing was started: sudo did not accept", "These items need it: Module two")
	if left, _ := os.ReadDir(m.marks); len(left) > 0 {
		t.Errorf("something ran: %v", left)
	}
	contains(t, m.kickstart(0, "run", "--yes", "one"), "OK  Module one")
}

// waitMark waits until a script has left a mark.
func (m *machine) waitMark(name string) {
	for range 400 {
		if m.mark(name) != "" {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	m.t.Errorf("no mark %s", name)
}

// hear undoes an ignored signal, from a test before or from the shell that started the tests.
// signal.Reset does not.
func hear(sig os.Signal) {
	ch := make(chan os.Signal, 1)
	signal.Notify(ch, sig)
	signal.Stop(ch)
}

func TestAct_ASignalStopsTheScript(t *testing.T) {
	for _, sig := range []syscall.Signal{syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGPIPE} {
		t.Run(sig.String(), func(t *testing.T) {
			hear(sig)
			m := newMachine(t, map[string]string{"one": "trap 'echo x >$M/ended; exit 0' TERM INT; echo x >$M/started; for i in $(seq 600); do sleep 0.1; done"}, three()...)
			go func() {
				m.waitMark("started")
				_ = syscall.Kill(os.Getpid(), sig)
			}()
			contains(t, m.kickstart(130, "run", "--yes", "one", "two"), "stopped  Module one", "not started  Module two")
			if m.mark("ended") == "" {
				t.Error("the script was not told to end")
			}
		})
	}
}

func TestAct_NohupOutlivesTheTerminal(t *testing.T) {
	signal.Ignore(syscall.SIGHUP)
	defer hear(syscall.SIGHUP)
	m := newMachine(t, map[string]string{"one": "echo x >$M/started; sleep 0.5"}, three()...)
	go func() {
		m.waitMark("started")
		_ = syscall.Kill(os.Getpid(), syscall.SIGHUP)
	}()
	m.kickstart(0, "run", "--yes", "one")
}

func TestAct_ASignalEndsAQuestion(t *testing.T) {
	hear(syscall.SIGINT)
	m := newMachine(t, map[string]string{"one": "touch $M/ran"}, three()...)
	r, w := io.Pipe()
	defer w.Close()
	m.cfg.Terminal, m.cfg.In = true, r
	time.AfterFunc(200*time.Millisecond, func() { _ = syscall.Kill(os.Getpid(), syscall.SIGINT) })
	contains(t, m.kickstart(130, "run", "one"), "nothing was changed")
}

func TestList(t *testing.T) {
	m := newMachine(t, nil, modules.Module{ID: "one", Label: "One <1>", Description: "first"}, modules.Module{ID: "mac-only", OS: "darwin"}, modules.Module{ID: "second"})
	if got := m.kickstart(0, "list"); got != "one      One <1>: first\nsecond   Module second\n" {
		t.Errorf("list:\n%s", got)
	}
	out := m.kickstart(0, "list", "--json")
	var items []map[string]string
	if err := json.Unmarshal([]byte(out), &items); err != nil || len(items) != 2 || items[0]["id"] != "one" || items[0]["label"] != "One <1>" {
		t.Errorf("%v: %s", err, out)
	}
	contains(t, out, "One <1>")
}

func TestStatus(t *testing.T) {
	there := modules.Installed{File: "/"}
	m := newMachine(t, map[string]string{
		"one": `mkdir -p "$KICKSTART_STATE_DIR/items"; printf 'file\t/etc/one\n' >"$KICKSTART_STATE_DIR/items/$KICKSTART_ID"`, "two": "exit 3", "four": "exit 7",
	}, modules.Module{ID: "one", Installed: there}, modules.Module{ID: "two"}, modules.Module{ID: "three"}, modules.Module{ID: "four"})
	m.kickstart(1, "run", "--yes", "one", "two", "four")
	out := m.kickstart(0, "status")
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if len(lines) != 5 || strings.Join(strings.Fields(lines[3]), " ") != "three - - -" {
		t.Errorf("status:\n%s", out)
	}
	contains(t, lines[1], "one ", "installed", "1 change ", "install 20")
	contains(t, lines[2], ", refused")
	contains(t, lines[4], ", failed (exit 7)")
	if strings.Contains(out, "/etc/one") {
		t.Error("the short status lists the changes")
	}

	out = m.kickstart(0, "status", "one")
	contains(t, out, "one, what kickstart changed:\n    file /etc/one\n", "one, log of the last run: "+m.cfg.Engine.State.User+"/logs/")
	if strings.Contains(out, "two") {
		t.Errorf("an item that was not asked for:\n%s", out)
	}

	out = m.kickstart(0, "status", "--json", "one", "three")
	var items []itemStatus
	if err := json.Unmarshal([]byte(out), &items); err != nil {
		t.Fatal(err)
	}
	if len(items) != 2 || !items[0].Installed || len(items[0].Changes) != 1 || items[0].Last == nil || items[0].Last.Action != "install" || items[1].Installed || items[1].Last != nil {
		t.Errorf("status: %s", out)
	}
}

func TestExport(t *testing.T) {
	absent := modules.Installed{File: "/no/such/file"}
	record := `mkdir -p "$KICKSTART_STATE_DIR/items"; printf 'file\t/etc/x\n' >"$KICKSTART_STATE_DIR/items/$KICKSTART_ID"; echo "$KICKSTART_USER_NAME" >$M/git`
	m := newMachine(t, map[string]string{"git": record, "alarm": record},
		modules.Module{ID: "found", Installed: modules.Installed{File: "/"}},
		modules.Module{ID: "absent", Installed: absent},
		modules.Module{ID: "traceless"},
		modules.Module{ID: "mac-only", OS: "darwin", Installed: modules.Installed{File: "/"}},
		modules.Module{ID: "git", Installed: absent, Inputs: []string{modules.InputGitIdentity}},
		modules.Module{ID: "alarm", Installed: absent, Root: true, Inputs: []string{modules.InputWebhook}})
	config := func(name string) {
		t.Helper()
		if err := os.WriteFile(os.Getenv("GIT_CONFIG_GLOBAL"), []byte("[user]\n\tname = \""+name+"\"\n\temail = ada@example.com\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	config("Ada")
	if out := m.kickstart(0, "export"); strings.Contains(out, "git") || strings.Contains(out, "absent") || strings.Contains(out, "KICKSTART_WEBHOOK") {
		t.Errorf("items that are not here:\n%s", out)
	}

	t.Setenv("KICKSTART_WEBHOOK", secret)
	m.kickstart(0, "run", "--yes", "git", "alarm")
	out := m.kickstart(0, "export")
	contains(t, out, "# Not known, add it yourself if you want it: traceless\n", "set KICKSTART_WEBHOOK for: alarm\n",
		"\n\nfound\ngit\nalarm\n\ngit.name = Ada\ngit.email = ada@example.com\n")

	// The next machine takes it as it is.
	next := newMachine(t, map[string]string{"git": record}, m.cfg.Modules...)
	t.Setenv("KICKSTART_WEBHOOK", secret)
	contains(t, next.kickstart(0, "run", "--yes", "--profile", next.file("profile", out)), "[3/3] Module alarm")
	if got := next.mark("git"); got != "Ada" {
		t.Errorf("git got the name %q", got)
	}

	config("Ada #1")
	if out := m.kickstart(0, "export"); strings.Contains(out, "git.name") {
		t.Errorf("a profile cannot hold this name:\n%s", out)
	}
}
