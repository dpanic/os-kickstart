// Package cli is the command line of kickstart, for everything but the menu.
package cli

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"slices"
	"strings"

	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

const help = `kickstart sets up this machine, and undoes it.

  kickstart                       open the menu
  kickstart list                  the items for this machine
  kickstart status [item...]      what is installed, and what kickstart changed
  kickstart run <item...>         install the items
  kickstart update <item...>      bring them to the newest version
  kickstart uninstall <item...>   take them back
  kickstart export                a profile with what is on this machine
  kickstart --version
  kickstart help

Options of run, update and uninstall:
  --dry-run        say what would happen, change nothing
  --yes            do not ask; a missing webhook or name is an error then
  --profile FILE   take the items from a file, one id on a line

Options of list and status:
  --json           for other programs

A profile can also hold "git.name = ..." and "git.email = ...". A webhook is a
secret, so it comes from the environment (KICKSTART_WEBHOOK) or is asked for.

Exit codes: 0 all fine, 1 something failed, 2 wrong use, 3 an item was refused
and nothing failed, 130 stopped.
`

// Config is what a command needs from the program and the machine.
type Config struct {
	Engine   engine.Config
	Modules  []modules.Module // all items
	Commit   string
	OS, Arch string
	In       io.Reader
	Out, Err io.Writer
	Terminal bool // somebody can answer questions
}

// usageError is a mistake in the command; nothing was done.
type usageError struct{ text string }

func (e usageError) Error() string { return e.text }

func usagef(format string, args ...any) error { return usageError{fmt.Sprintf(format, args...)} }

// errStopped means that the user gave up before anything was started.
var errStopped = errors.New("nothing was changed")

type options struct {
	json, yes, dryRun bool
	profile           string
	ids               []string
}

// Run executes the command in args and returns the exit code of the program.
func Run(cfg Config, args []string) int {
	code, err := cfg.dispatch(args)
	var usage usageError
	switch {
	case errors.As(err, &usage):
		fmt.Fprintf(cfg.Err, "kickstart: %v\nSee: kickstart help\n", err)
		return engine.ExitUsage
	case errors.Is(err, errStopped):
		fmt.Fprintf(cfg.Err, "\nStopped, %v.\n", err)
		return engine.ExitStopped
	case err != nil:
		fmt.Fprintf(cfg.Err, "kickstart: %v\n", err)
		return engine.ExitFailed
	}
	return code
}

func (c Config) dispatch(args []string) (int, error) {
	if len(args) == 0 {
		return 0, usagef("no command")
	}
	name := args[0]
	switch name {
	case "help", "-h", "--help":
		fmt.Fprint(c.Out, help)
		return 0, nil
	case "--version":
		fmt.Fprintf(c.Out, "kickstart %s (%s)\n", c.Engine.Version, c.Commit)
		return 0, nil
	}
	commands := []string{"list", "status", "run", "update", "uninstall", "export"}
	if !slices.Contains(commands, name) {
		return 0, usagef("unknown command %q%s", name, didYouMean(name, append(commands, "help")))
	}

	opt, err := parse(name, args[1:])
	if errors.Is(err, flag.ErrHelp) {
		fmt.Fprint(c.Out, help)
		return 0, nil
	}
	if err != nil {
		return 0, usageError{err.Error()}
	}
	switch name {
	case "list":
		if len(opt.ids) > 0 {
			return 0, usagef("list takes no items; use status")
		}
		return 0, c.list(opt)
	case "status":
		return 0, c.status(context.Background(), opt)
	case "export":
		if len(opt.ids) > 0 {
			return 0, usagef("export takes no items, it finds them itself")
		}
		c.export(context.Background())
		return 0, nil
	case "update":
		return c.act(engine.Update, opt)
	case "uninstall":
		return c.act(engine.Uninstall, opt)
	}
	return c.act(engine.Install, opt)
}

// parse takes options before, between and after the items.
func parse(name string, args []string) (options, error) {
	var opt options
	set := flag.NewFlagSet(name, flag.ContinueOnError)
	set.SetOutput(io.Discard)
	switch name {
	case "export":
	case "list", "status":
		set.BoolVar(&opt.json, "json", false, "")
	default:
		set.BoolVar(&opt.yes, "yes", false, "")
		set.BoolVar(&opt.dryRun, "dry-run", false, "")
		set.StringVar(&opt.profile, "profile", "", "")
	}
	for {
		if err := set.Parse(args); err != nil {
			return opt, err
		}
		if set.NArg() == 0 {
			return opt, nil
		}
		opt.ids = append(opt.ids, set.Arg(0))
		args = set.Args()[1:]
	}
}

// wanted is an item that the user asked for; from is the place in a profile.
type wanted struct{ id, from string }

// pick returns the items in the order of the menu, which is the order they are tested in.
func (c Config) pick(want []wanted) ([]modules.Module, error) {
	here := modules.ForMachine(c.Modules, c.OS, c.Arch)
	picked := map[string]bool{}
	var wrong []string
	for _, w := range want {
		at := slices.IndexFunc(c.Modules, func(m modules.Module) bool { return m.ID == w.id })
		switch {
		case at < 0:
			var ids []string
			for _, m := range here {
				ids = append(ids, m.ID)
			}
			wrong = append(wrong, fmt.Sprintf("%sunknown item %q%s", w.from, w.id, didYouMean(w.id, ids)))
		case !c.Modules[at].RunsOn(c.OS, c.Arch):
			wrong = append(wrong, fmt.Sprintf("%s%s is not available on %s/%s", w.from, w.id, c.OS, c.Arch))
		}
		picked[w.id] = true
	}
	if len(wrong) > 0 {
		return nil, usageError{strings.Join(wrong, "\nkickstart: ")}
	}
	return slices.DeleteFunc(here, func(m modules.Module) bool { return !picked[m.ID] }), nil
}
