package cli

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/charmbracelet/lipgloss"
	"github.com/dpanic/os-kickstart/internal/detect"
	"github.com/dpanic/os-kickstart/internal/engine"
	"github.com/dpanic/os-kickstart/internal/modules"
	"github.com/dpanic/os-kickstart/internal/sudo"
	"golang.org/x/term"
)

// act installs, updates or uninstalls the items, after a yes.
func (c Config) act(mode engine.Mode, opt options) (int, error) {
	var want []wanted
	var fromProfile engine.Inputs
	if opt.profile != "" {
		var err error
		if want, fromProfile, err = readProfile(opt.profile); err != nil {
			return 0, err
		}
	}
	for _, id := range opt.ids {
		want = append(want, wanted{id: id})
	}
	if len(want) == 0 {
		return 0, usagef("nothing to %s: name an item, or a file with --profile", mode)
	}
	items, err := c.pick(want)
	if err != nil {
		return 0, err
	}
	if opt.dryRun {
		fmt.Fprintf(c.Out, "Dry run: kickstart would %s %s. Nothing is changed.\n", mode, count(len(items), "item"))
		c.explain(items, mode)
		return 0, nil
	}
	if !opt.yes && !c.Terminal {
		return 0, usagef("nobody can answer here: add --yes to %s without a question, or --dry-run to see what would happen", mode)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	defer onSignal(cancel)()

	if !opt.yes {
		fmt.Fprintf(c.Out, "kickstart will %s %s:\n", mode, count(len(items), "item"))
		c.explain(items, mode)
		fmt.Fprintln(c.Out)
	}
	in, err := c.inputs(ctx, items, mode, fromProfile, !opt.yes)
	if err != nil {
		return 0, err
	}
	if !opt.yes {
		answer, err := c.ask(ctx, "Continue? [y/N] ", false)
		if err != nil {
			return 0, err
		}
		if a := strings.ToLower(answer); a != "y" && a != "yes" {
			return 0, errStopped
		}
	}
	return c.execute(ctx, items, mode, in), nil
}

// onSignal calls stop when the user or the system wants the program to end. The returned function
// ends that.
func onSignal(stop func()) func() {
	sigs := make(chan os.Signal, 1)
	// SIGPIPE: the output goes to a program that has ended. Unhandled, it would end kickstart at once
	// and leave the script running.
	for _, sig := range []os.Signal{syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGPIPE} {
		if !signal.Ignored(sig) { // nohup
			signal.Notify(sigs, sig)
		}
	}
	done := make(chan struct{})
	go func() {
		select {
		case <-sigs:
			stop()
		case <-done:
		}
	}()
	return func() { signal.Stop(sigs); close(done) }
}

// explain says what each item would do.
func (c Config) explain(items []modules.Module, mode engine.Mode) {
	for _, m := range items {
		fmt.Fprintf(c.Out, "\n%s (%s)\n", m.Label, m.ID)
		line := func(what, text string) { fmt.Fprintf(c.Out, "    %-8s %s\n", what, text) }

		line("script", strings.Join(append([]string{"modules/" + m.Script}, engine.Args(m, mode)...), " "))
		var others []string
		for _, o := range c.Modules {
			if o.RecordID == m.RecordID && !slices.ContainsFunc(items, func(i modules.Module) bool { return i.ID == o.ID }) {
				others = append(others, o.ID)
			}
		}
		if len(others) > 0 {
			line("shared", "the same component also does "+strings.Join(others, ", "))
		}
		switch {
		case m.Root:
			line("sudo", "yes, the whole script runs as root")
		case m.AsksSudo(c.OS, mode == engine.Uninstall, detect.Found):
			line("sudo", "yes, for some of its commands")
		default:
			line("sudo", "no")
		}
		if mode == engine.Install && slices.Contains(m.Inputs, modules.InputGitIdentity) {
			line("needs", "a name and an e-mail for git")
		}
		if mode == engine.Install && slices.Contains(m.Inputs, modules.InputWebhook) {
			line("needs", "the address of a Slack webhook (KICKSTART_WEBHOOK)")
		}
		changes, err := c.Engine.State.Changes(m)
		switch {
		case err != nil:
			line("record", "cannot be read: "+err.Error())
		case len(changes) == 0:
			line("record", "none")
		default:
			line("record", count(len(changes), "change"))
			for _, change := range changes {
				line("", "  "+change)
			}
		}
	}
}

// inputs collects what the scripts want to know. What is set already is not asked for.
func (c Config) inputs(ctx context.Context, items []modules.Module, mode engine.Mode, in engine.Inputs, mayAsk bool) (engine.Inputs, error) {
	if mode == engine.Uninstall {
		return engine.Inputs{}, nil
	}
	fill := func(to *string, missing, question string, secret bool, sources ...func() string) error {
		for _, source := range sources {
			if *to == "" {
				*to = strings.TrimSpace(source())
			}
		}
		// An update keeps what the first run has stored.
		if *to != "" || mode == engine.Update {
			return nil
		}
		if !mayAsk {
			return usageError{missing}
		}
		answer, err := c.ask(ctx, question, secret)
		if err != nil {
			return err
		}
		if answer == "" {
			return usageError{missing}
		}
		*to = answer
		return nil
	}
	env := func(name string) func() string { return func() string { return os.Getenv(name) } }

	if modules.AnyNeeds(items, modules.InputGitIdentity) {
		const missing = "shell-git needs a name and an e-mail: git.name and git.email in a profile, or KICKSTART_USER_NAME and KICKSTART_USER_EMAIL in the environment"
		if err := fill(&in.Name, missing, "Name for git: ", false, env("KICKSTART_USER_NAME"), gitConfig(ctx, "user.name")); err != nil {
			return in, err
		}
		if err := fill(&in.Email, missing, "E-mail for git: ", false, env("KICKSTART_USER_EMAIL"), gitConfig(ctx, "user.email")); err != nil {
			return in, err
		}
	}
	if modules.AnyNeeds(items, modules.InputWebhook) {
		const missing = "these items need the address of a Slack webhook: set KICKSTART_WEBHOOK in the environment"
		if err := fill(&in.Webhook, missing, "Slack webhook (not shown): ", true, env("KICKSTART_WEBHOOK")); err != nil {
			return in, err
		}
	}
	return in, nil
}

func gitConfig(ctx context.Context, key string) func() string {
	return func() string {
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, "git", "config", "--global", key).Output()
		if err != nil {
			return ""
		}
		return string(out)
	}
}

// ask reads one line from the user. A secret does not show on the terminal.
func (c Config) ask(ctx context.Context, question string, secret bool) (string, error) {
	fmt.Fprint(c.Out, question)
	restore := func() {}
	read := readLine
	if f, ok := c.In.(*os.File); ok && secret && term.IsTerminal(int(f.Fd())) {
		if old, err := term.GetState(int(f.Fd())); err == nil {
			restore = func() { _ = term.Restore(int(f.Fd()), old) }
		}
		read = func(io.Reader) (string, error) {
			defer fmt.Fprintln(c.Out)
			text, err := term.ReadPassword(int(f.Fd()))
			return string(text), err
		}
	}

	type answer struct {
		text string
		err  error
	}
	got := make(chan answer, 1)
	go func() {
		text, err := read(c.In)
		got <- answer{strings.TrimSpace(text), err}
	}()
	select {
	case a := <-got:
		if a.err != nil {
			return "", errStopped
		}
		return a.text, nil
	case <-ctx.Done():
		// The read cannot be ended, and it would leave the terminal without an echo.
		restore()
		return "", errStopped
	}
}

// readLine takes nothing after the line, because sudo may read its password from the same place.
func readLine(r io.Reader) (string, error) {
	var line []byte
	one := make([]byte, 1)
	for {
		n, err := r.Read(one)
		if n > 0 {
			if one[0] == '\n' {
				return string(line), nil
			}
			line = append(line, one[0])
		}
		if err != nil {
			return "", err
		}
	}
}

// execute runs the items and shows their output as it comes.
func (c Config) execute(ctx context.Context, items []modules.Module, mode engine.Mode, in engine.Inputs) int {
	r := engine.New(c.Engine)
	r.Plan(items, mode, in)
	defer context.AfterFunc(ctx, r.Stop)()

	if names := engine.AskSudo(items, mode); len(names) > 0 && !sudo.Ready() {
		p := &sudo.Prompt{}
		p.SetStdin(c.In)
		p.SetStdout(c.Out)
		p.SetStderr(c.Err)
		err := p.Run()
		if err != nil {
			// Ctrl+C ends sudo too, and that can be seen here before the signal.
			select {
			case <-ctx.Done():
			case <-time.After(200 * time.Millisecond):
				r.Fail(fmt.Errorf("%w. These items need it: %s", err, strings.Join(names, ", ")))
			}
		}
	}

	if r.Err() == nil && ctx.Err() == nil {
		// Colors only on a terminal; the renderer finds that out from the writer.
		styles := lipgloss.NewRenderer(c.Out)
		head := styles.NewStyle().Bold(true)
		good, bad := styles.NewStyle().Foreground(lipgloss.Color("78")), styles.NewStyle().Foreground(lipgloss.Color("196"))
		steps := r.Steps()
		r.Do(func(e engine.Event) {
			switch {
			case e.Begins:
				fmt.Fprintln(c.Out, head.Render(fmt.Sprintf("[%d/%d] %s", e.Step+1, len(steps), steps[e.Step].Label())))
			case e.Result == nil:
				fmt.Fprintln(c.Out, e.Line)
			case e.Result.OK():
				fmt.Fprintln(c.Out, good.Render(e.Result.Status())+"\n")
			default:
				fmt.Fprintln(c.Out, bad.Render(e.Result.Status())+"\n")
			}
		})
	}
	r.Close()
	r.Report(c.Out)
	return r.ExitCode()
}
