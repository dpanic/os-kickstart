package runner_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/dpanic/os-kickstart/v2/internal/runner"
)

func waitForFile(t *testing.T, path string) string {
	t.Helper()
	for range 200 {
		if data, err := os.ReadFile(path); err == nil && len(data) > 0 {
			return strings.TrimSpace(string(data))
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("%s never appeared", path)
	return ""
}

func running(t *testing.T, pid string) bool {
	t.Helper()
	n, err := strconv.Atoi(pid)
	if err != nil {
		t.Fatal(err)
	}
	return !errors.Is(syscall.Kill(n, 0), syscall.ESRCH)
}

// stopRun starts a script, cancels it once it has written its pid, and returns the result and the pid.
func stopRun(t *testing.T, body string, p runner.Params) (runner.Result, string) {
	t.Helper()
	dir := t.TempDir()
	pidFile := filepath.Join(dir, "pid")
	writeScript(t, dir, "modules/t/a.sh", "#!/bin/bash\n"+strings.ReplaceAll(body, "PIDFILE", pidFile))
	p.TmpDir, p.Script = dir, "t/a.sh"

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan runner.Result, 1)
	go func() {
		res, err := runner.Run(ctx, p)
		if err != nil {
			t.Error(err)
		}
		done <- res
	}()
	pid := waitForFile(t, pidFile)
	cancel()
	select {
	case res := <-done:
		return res, pid
	case <-time.After(40 * time.Second):
		t.Fatal("Run did not return after the cancel")
		return runner.Result{}, ""
	}
}

func TestRun_CancelLetsTheScriptCleanUp(t *testing.T) {
	t.Parallel()
	mark := filepath.Join(t.TempDir(), "mark")
	res, pid := stopRun(t, fmt.Sprintf("trap 'echo done >%s; exit 3' TERM\necho $$ >PIDFILE\nwhile :; do sleep 0.1; done", mark), runner.Params{})
	if !res.Interrupted || res.Alive || res.ExitCode == 0 {
		t.Errorf("result = %+v", res)
	}
	if running(t, pid) {
		t.Error("the script still runs")
	}
	if waitForFile(t, mark) != "done" {
		t.Error("the script had no time to clean up")
	}
}

func TestRun_CancelKillsAScriptThatIgnoresIt(t *testing.T) {
	t.Parallel()
	res, pid := stopRun(t, "trap '' TERM\necho $$ >PIDFILE\nwhile :; do sleep 0.1; done", runner.Params{StopWait: 300 * time.Millisecond})
	if !res.Interrupted || res.Alive {
		t.Errorf("result = %+v", res)
	}
	if running(t, pid) {
		t.Error("the script still runs")
	}
}

// Needs real sudo without a password, so it runs only where that is set up on purpose: a normal
// user cannot signal a script of root.
func TestRun_CancelStopsAScriptOfRoot(t *testing.T) {
	if os.Getenv("KICKSTART_TEST_SUDO") != "1" {
		t.Skip("set KICKSTART_TEST_SUDO=1 on a throwaway machine with passwordless sudo")
	}
	for name, tc := range map[string]struct {
		body string
		sudo bool
	}{
		"started with sudo":     {"echo $$ >PIDFILE\nwhile :; do sleep 0.1; done", true},
		"root ignores the stop": {"trap '' TERM HUP\necho $$ >PIDFILE\nwhile :; do sleep 0.1; done", true},
		"calls sudo inside":     {"sudo bash -c 'echo $$ >PIDFILE; while :; do sleep 0.1; done'", false},
	} {
		t.Run(name, func(t *testing.T) {
			res, pid := stopRun(t, tc.body, runner.Params{Sudo: tc.sudo, StopWait: 2 * time.Second})
			if !res.Interrupted || res.Alive {
				t.Errorf("result = %+v", res)
			}
			if running(t, pid) {
				t.Error("the script still runs")
			}
		})
	}
}

// Needs real sudo, see above: it drops the environment unless it is told not to.
func TestRun_RootGetsTheEnvironmentAndStdin(t *testing.T) {
	if os.Getenv("KICKSTART_TEST_SUDO") != "1" {
		t.Skip("set KICKSTART_TEST_SUDO=1 on a throwaway machine with passwordless sudo")
	}
	dir := t.TempDir()
	writeScript(t, dir, "modules/t/a.sh", "#!/bin/bash\nread -r secret\necho \"$(id -u) $KICKSTART_ID $secret $*\"\ntr '\\0' ' ' </proc/$PPID/cmdline")
	res, err := runner.Run(t.Context(), runner.Params{TmpDir: dir, Script: "t/a.sh", Sudo: true, Env: map[string]string{"KICKSTART_ID": "x"}, Stdin: "https://secret\n"})
	if err != nil {
		t.Fatal(err)
	}
	first, cmdline, _ := strings.Cut(res.Output, "\n")
	if first != "0 x https://secret " {
		t.Errorf("the script says %q", first)
	}
	if strings.Contains(cmdline, "secret") || !strings.Contains(cmdline, "sudo") {
		t.Errorf("the command line of sudo: %q", cmdline)
	}
}

func TestRun_LongLineDoesNotBlock(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/t/a.sh", "#!/bin/bash\nhead -c 300000 /dev/zero | tr '\\0' x\necho; echo last")
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	var last string
	res, err := runner.Run(ctx, runner.Params{TmpDir: dir, Script: "t/a.sh", OnLine: func(l string) { last = l }})
	if err != nil {
		t.Fatal(err)
	}
	if res.ExitCode != 0 || res.Interrupted {
		t.Errorf("exit %d, interrupted %v", res.ExitCode, res.Interrupted)
	}
	if len(res.Output) != 300000+len("\nlast\n") || last != "last" {
		t.Errorf("output of %d bytes, last line %q", len(res.Output), last)
	}
}

func TestRun_BackgroundChildDoesNotFailTheScript(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/t/a.sh", "#!/bin/bash\nsleep 30 &\necho $! >"+dir+"/pid\necho ok")
	res, err := runner.Run(context.Background(), runner.Params{TmpDir: dir, Script: "t/a.sh"})
	if err != nil {
		t.Fatal(err)
	}
	if res.ExitCode != 0 || res.Output != "ok\n" {
		t.Errorf("exit %d, output %q", res.ExitCode, res.Output)
	}
	if res.Duration > 10*time.Second {
		t.Errorf("waited %s for the child", res.Duration)
	}
	if pid := waitForFile(t, dir+"/pid"); running(t, pid) {
		n, _ := strconv.Atoi(pid)
		_ = syscall.Kill(n, syscall.SIGKILL)
	} else {
		t.Error("a normal end of the script must leave its child alone")
	}
}
