package runner

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
)

const (
	// maxLine is the longest piece of output handled at once.
	maxLine = 64 * 1024
	// drainWait is how long output may still arrive after the script itself has ended.
	drainWait = 2 * time.Second
	// defaultStopWait is how long a script has to end by itself before it is killed.
	defaultStopWait = 10 * time.Second
)

var ansiRe = regexp.MustCompile(`\x1b\[[0-9;]*[a-zA-Z]`)

// StripANSI removes ANSI escape codes from a string.
func StripANSI(s string) string {
	return ansiRe.ReplaceAllString(s, "")
}

// Result holds the outcome of a script execution.
type Result struct {
	ExitCode    int
	Output      string
	Duration    time.Duration
	LogFile     string
	Interrupted bool // the context ended before the script did
	Alive       bool // the script could not be stopped and may still run
}

// Params configures a single script run.
type Params struct {
	TmpDir   string
	Script   string // relative to modules/, e.g. "shell/install.sh"
	Args     []string
	Env      map[string]string // extra env vars; they reach a script of root too, and sudo's log
	Stdin    string            // what the script can read; nothing when empty
	OnLine   func(string)      // called per line (ANSI-stripped), may be nil
	LogDir   string            // if set, writes a log file here
	LogName  string            // what the log file is called after its time
	Sudo     bool              // run with sudo bash
	StopWait time.Duration     // time to end by itself after a cancel; 0 means 10 s
}

// Run executes a shell script and captures its output. When ctx ends, it stops the script
// and everything the script started, and returns only then or when that has failed.
func Run(ctx context.Context, p Params) (Result, error) {
	args := []string{"bash", filepath.Join(p.TmpDir, "modules", p.Script)}
	if p.Sudo {
		// -n: a script in the background can never answer a password prompt.
		// sudo drops the environment but for the names it is given.
		names := strings.Join(slices.Sorted(maps.Keys(p.Env)), ",")
		args = append([]string{"sudo", "-n", "--preserve-env=" + names}, args...)
	}
	args = append(args, p.Args...)

	cmd := exec.Command(args[0], args[1:]...)
	// Its own process group, so that a stop reaches the children too.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Env = os.Environ()
	for k, v := range p.Env {
		cmd.Env = append(cmd.Env, k+"="+v)
	}

	if p.Stdin != "" {
		cmd.Stdin = strings.NewReader(p.Stdin)
	}

	var output strings.Builder
	sink := io.Writer(&output)
	var logPath string
	if p.LogDir != "" {
		logFile, err := createLog(p.LogDir, p.LogName)
		if err != nil {
			return Result{}, err
		}
		defer logFile.Close()
		logPath = logFile.Name()
		sink = io.MultiWriter(&output, logFile)
	}

	// A pipe of our own: Wait then returns with the script, not with the last child that holds its output.
	pr, pw, err := os.Pipe()
	if err != nil {
		return Result{}, fmt.Errorf("create output pipe: %w", err)
	}
	defer pr.Close()
	cmd.Stdout, cmd.Stderr = pw, pw

	start := time.Now()
	err = cmd.Start()
	pw.Close()
	if err != nil {
		return Result{}, fmt.Errorf("start script: %w", err)
	}

	read := make(chan struct{})
	go func() {
		defer close(read)
		copyLines(pr, sink, p.OnLine)
	}()
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()

	res := Result{LogFile: logPath}
	select {
	case err := <-exited:
		res.ExitCode = exitCode(err)
	case <-ctx.Done():
		wait := p.StopWait
		if wait == 0 {
			wait = defaultStopWait
		}
		gone, forced := stopGroup(cmd.Process.Pid, wait)
		res.Interrupted = true
		res.ExitCode = -1
		// sudo runs a script outside our group; after a kill only the end of its output shows that it has ended.
		res.Alive = !gone || forced && !closedWithin(read, killWait)
	}

	if !closedWithin(read, drainWait) {
		_ = pr.SetReadDeadline(time.Now())
		<-read
	}
	res.Output = output.String()
	res.Duration = time.Since(start)
	return res, nil
}

// createLog never opens a log that is there already: two runs can start in the same second.
func createLog(dir, name string) (*os.File, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create log dir: %w", err)
	}
	base := filepath.Join(dir, time.Now().Format("20060102-150405")+"-"+name)
	path := base + ".log"
	for n := 2; ; n++ {
		f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
		if err == nil {
			return f, nil
		}
		if !errors.Is(err, fs.ErrExist) {
			return nil, fmt.Errorf("create log file: %w", err)
		}
		path = fmt.Sprintf("%s-%d.log", base, n)
	}
}

// copyLines passes output on line by line until r ends. A line longer than maxLine is passed on
// in pieces, so output without a newline never blocks the script.
func copyLines(r io.Reader, sink io.Writer, onLine func(string)) {
	br := bufio.NewReaderSize(r, maxLine)
	for {
		piece, err := br.ReadSlice('\n')
		if len(piece) > 0 {
			_, _ = sink.Write(piece)
			if onLine != nil {
				line := strings.TrimRight(string(piece), "\r\n")
				// A progress display goes back to the start of its line; only its last state counts.
				onLine(StripANSI(line[strings.LastIndexByte(line, '\r')+1:]))
			}
		}
		if err != nil && !errors.Is(err, bufio.ErrBufferFull) {
			return
		}
	}
}

func closedWithin(ch <-chan struct{}, d time.Duration) bool {
	select {
	case <-ch:
		return true
	case <-time.After(d):
		return false
	}
}

func exitCode(err error) int {
	if err == nil {
		return 0
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		return exitErr.ExitCode()
	}
	return -1
}
