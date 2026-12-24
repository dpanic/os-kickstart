package runner_test

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/dpanic/os-kickstart/v2/internal/runner"
)

func writeScript(t *testing.T, dir, relPath, content string) string {
	t.Helper()
	full := filepath.Join(dir, relPath)
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
	return full
}

func TestRun_CapturesOutput(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/run.sh", "#!/bin/bash\necho hello\necho world")

	var lines []string
	onLine := func(line string) { lines = append(lines, line) }

	result, err := runner.Run(context.Background(), runner.Params{
		TmpDir: dir,
		Script: "test/run.sh",
		OnLine: onLine,
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.ExitCode != 0 {
		t.Errorf("expected exit 0, got %d", result.ExitCode)
	}
	if len(lines) < 2 {
		t.Fatalf("expected >=2 lines, got %d", len(lines))
	}
	if lines[0] != "hello" {
		t.Errorf("expected 'hello', got %q", lines[0])
	}
}

func TestRun_ProgressShowsItsLastState(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/run.sh", `printf ' 5%%\r50%%\r100%% done\r\n'; printf 'plain\r\n'`)

	var lines []string
	result, err := runner.Run(context.Background(), runner.Params{TmpDir: dir, Script: "test/run.sh", OnLine: func(line string) { lines = append(lines, line) }})
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(lines, "|"); got != "100% done|plain" {
		t.Errorf("lines: %q", got)
	}
	if !strings.Contains(result.Output, "50%") {
		t.Errorf("the full output lacks a state: %q", result.Output)
	}
}

func TestRun_CapturesExitCode(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/fail.sh", "#!/bin/bash\nexit 42")

	result, err := runner.Run(context.Background(), runner.Params{
		TmpDir: dir,
		Script: "test/fail.sh",
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.ExitCode != 42 {
		t.Errorf("expected exit 42, got %d", result.ExitCode)
	}
}

func TestRun_PassesArguments(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/args.sh", "#!/bin/bash\necho \"$@\"")

	var lines []string
	onLine := func(line string) { lines = append(lines, line) }

	_, err := runner.Run(context.Background(), runner.Params{
		TmpDir: dir,
		Script: "test/args.sh",
		Args:   []string{"zsh", "--update"},
		OnLine: onLine,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(lines) == 0 {
		t.Fatal("expected output")
	}
	if lines[0] != "zsh --update" {
		t.Errorf("arguments %q", lines[0])
	}
}

func TestRun_ContextCancellation(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/slow.sh", "#!/bin/bash\nsleep 60")

	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()

	result, err := runner.Run(ctx, runner.Params{
		TmpDir: dir,
		Script: "test/slow.sh",
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.ExitCode == 0 {
		t.Error("expected non-zero exit on cancellation")
	}
	if result.Duration > 5*time.Second {
		t.Error("cancellation took too long")
	}
}

func TestRun_EveryRunHasItsOwnLog(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	logDir := filepath.Join(dir, "logs")
	writeScript(t, dir, "modules/test/log.sh", "#!/bin/bash\necho logme $1")

	for i := range 3 {
		word := strconv.Itoa(i)
		result, err := runner.Run(context.Background(), runner.Params{TmpDir: dir, Script: "test/log.sh", Args: []string{word}, LogDir: logDir, LogName: "item"})
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(filepath.Base(result.LogFile), "-item") {
			t.Errorf("the name does not say which item: %s", result.LogFile)
		}
		if data, err := os.ReadFile(result.LogFile); err != nil || string(data) != "logme "+word+"\n" {
			t.Errorf("log %q, %v", data, err)
		}
		if info, err := os.Stat(result.LogFile); err != nil || info.Mode().Perm() != 0o600 {
			t.Errorf("the log is open to others: %v, %v", info.Mode(), err)
		}
	}
	if logs, _ := filepath.Glob(logDir + "/*"); len(logs) != 3 {
		t.Errorf("logs: %q", logs)
	}
}

func TestRun_EnvVars(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/env.sh", "#!/bin/bash\necho $KICKSTART_USER_NAME")

	var lines []string
	onLine := func(line string) { lines = append(lines, line) }

	_, err := runner.Run(context.Background(), runner.Params{
		TmpDir: dir,
		Script: "test/env.sh",
		Env:    map[string]string{"KICKSTART_USER_NAME": "TestUser"},
		OnLine: onLine,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(lines) == 0 || lines[0] != "TestUser" {
		t.Errorf("expected 'TestUser', got %v", lines)
	}
}

func TestRun_StripANSI(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeScript(t, dir, "modules/test/color.sh", `#!/bin/bash
printf '\033[32mgreen\033[0m\n'`)

	var lines []string
	onLine := func(line string) { lines = append(lines, line) }

	_, err := runner.Run(context.Background(), runner.Params{
		TmpDir: dir,
		Script: "test/color.sh",
		OnLine: onLine,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(lines) == 0 {
		t.Fatal("expected output")
	}
	if strings.Contains(lines[0], "\033") {
		t.Error("ANSI codes should be stripped for OnLine callback")
	}
	if lines[0] != "green" {
		t.Errorf("expected 'green', got %q", lines[0])
	}
}
