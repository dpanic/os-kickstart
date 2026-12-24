// Package modules reads the definitions of the menu items, modules/<dir>/module.json.
package modules

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"path"
	"regexp"
	"slices"
	"strings"
)

// Module is one item: an entry of the menu and a name on the command line.
type Module struct {
	ID              string    `json:"id"`                        // unique, e.g. "kernel-sysctl"
	Order           int       `json:"order"`                     // place among all items, unique
	Script          string    `json:"script"`                    // below modules/, e.g. "kernel/optimize.sh"
	Component       string    `json:"component,omitempty"`       // the part of the script, if it has parts
	Label           string    `json:"label"`                     // name in the menu
	Description     string    `json:"description,omitempty"`     // a few words after the name
	Readme          string    `json:"readme"`                    // sentence for the table in README.md
	Category        string    `json:"category"`                  // "optimization" or "installation"
	Subsection      string    `json:"subsection,omitempty"`      // group of an installation, e.g. "Shell"
	OS              string    `json:"os"`                        // "all", "linux" or "darwin"
	Arch            string    `json:"arch,omitempty"`            // the only Linux architecture with a build
	Root            bool      `json:"root,omitempty"`            // the whole script runs with sudo
	Sudo            string    `json:"sudo,omitempty"`            // where the script calls sudo itself: "all" or "linux"
	SudoUnlessFound []string  `json:"sudoUnlessFound,omitempty"` // Linux: sudo only to install these commands
	Inputs          []string  `json:"inputs,omitempty"`          // InputGitIdentity, InputWebhook
	Installed       Installed `json:"installed,omitzero"`        // the trace of the item on a machine
	Update          *Update   `json:"update,omitempty"`          // how to find its version and the newest one
}

// What a script can ask the user for.
const (
	InputGitIdentity = "git-identity"
	InputWebhook     = "webhook"
)

// Installed says what shows that an item is on this machine; at most one field is set.
type Installed struct {
	Cmd  string `json:"cmd,omitempty"`  // a command that is found
	File string `json:"file,omitempty"` // a path that exists
	Grep *Grep  `json:"grep,omitempty"`
}

// Grep is a file that contains a text.
type Grep struct {
	File string `json:"file"`
	Text string `json:"text"`
}

// Update compares the installed version with the newest release.
type Update struct {
	Command []string `json:"command"` // prints the installed version
	Pattern string   `json:"pattern"` // its first group is the version
	Source  string   `json:"source"`  // SourceGo, or SourceGitHub and owner/repo
}

// Where the newest version comes from.
const (
	SourceGo     = "go.dev"
	SourceGitHub = "github:"
)

// The id is also a file name and an argument on the command line.
var idRe = regexp.MustCompile(`^[a-z0-9]+(-[a-z0-9]+)*$`)

// Load reads and checks all definitions and returns the items in their order.
func Load(assets fs.FS) ([]Module, error) {
	files, err := fs.Glob(assets, "modules/*/module.json")
	if err != nil {
		return nil, err
	}
	var all []Module
	for _, file := range files {
		mods, err := readFile(assets, file)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", file, err)
		}
		all = append(all, mods...)
	}
	if len(all) == 0 {
		return nil, errors.New("no modules/*/module.json defines an item")
	}

	slices.SortStableFunc(all, func(a, b Module) int { return cmp.Compare(a.Order, b.Order) })
	ids := map[string]bool{}
	for i, m := range all {
		if ids[m.ID] {
			return nil, fmt.Errorf("two items have the id %q", m.ID)
		}
		ids[m.ID] = true
		if i > 0 && all[i-1].Order == m.Order {
			return nil, fmt.Errorf("%s and %s have the same order %d", all[i-1].ID, m.ID, m.Order)
		}
	}
	return all, nil
}

func readFile(assets fs.FS, file string) ([]Module, error) {
	data, err := fs.ReadFile(assets, file)
	if err != nil {
		return nil, err
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	var mods []Module
	if err := dec.Decode(&mods); err != nil {
		return nil, err
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, errors.New("text after the list")
	}
	for i, m := range mods {
		if err := m.check(assets, path.Dir(file)); err != nil {
			return nil, fmt.Errorf("item %d (%s): %w", i+1, m.ID, err)
		}
	}
	return mods, nil
}

// check finds the mistakes that would otherwise show only on a user's machine.
func (m Module) check(assets fs.FS, dir string) error {
	traces := 0
	for _, set := range []bool{m.Installed.Cmd != "", m.Installed.File != "", m.Installed.Grep != nil} {
		if set {
			traces++
		}
	}
	unknownInput := slices.ContainsFunc(m.Inputs, func(in string) bool { return in != InputGitIdentity && in != InputWebhook })
	script := path.Join("modules", m.Script)
	switch {
	case !idRe.MatchString(m.ID):
		return errors.New("id must be lower case words joined by -")
	case m.Label == "" || m.Readme == "":
		return errors.New("label and readme are required")
	case path.Dir(script) != dir:
		return fmt.Errorf("script %q is not next to the definition", m.Script)
	case m.Category != "optimization" && m.Category != "installation":
		return fmt.Errorf("unknown category %q", m.Category)
	case m.Category == "installation" && m.Subsection == "":
		return errors.New("an installation needs a subsection")
	case !slices.Contains([]string{"all", "linux", "darwin"}, m.OS):
		return fmt.Errorf("unknown os %q", m.OS)
	case !slices.Contains([]string{"", "all", "linux"}, m.Sudo):
		return fmt.Errorf("unknown sudo %q", m.Sudo)
	case unknownInput:
		return fmt.Errorf("unknown input in %q", m.Inputs)
	case traces > 1:
		return errors.New("installed takes one of cmd, file and grep")
	}
	if _, err := fs.Stat(assets, script); err != nil {
		return err
	}
	if m.Update == nil {
		return nil
	}
	re, err := regexp.Compile(m.Update.Pattern)
	if err != nil {
		return err
	}
	owner, repo, _ := strings.Cut(strings.TrimPrefix(m.Update.Source, SourceGitHub), "/")
	switch {
	case len(m.Update.Command) == 0 || re.NumSubexp() < 1:
		return errors.New("update needs a command and a pattern with a group")
	case m.Update.Source != SourceGo && (!strings.HasPrefix(m.Update.Source, SourceGitHub) || owner == "" || repo == ""):
		return fmt.Errorf("unknown update source %q", m.Update.Source)
	}
	return nil
}

// ForMachine returns the items that can be installed on the given OS and architecture.
func ForMachine(all []Module, goos, goarch string) []Module {
	var here []Module
	for _, m := range all {
		if m.RunsOn(goos, goarch) {
			here = append(here, m)
		}
	}
	return here
}

// RunsOn reports whether the item can be installed on the given OS and architecture.
func (m Module) RunsOn(goos, goarch string) bool {
	return (m.OS == "all" || m.OS == goos) && (goos != "linux" || m.Arch == "" || m.Arch == goarch)
}

// AsksSudo reports whether running the module leads to a call of sudo. found tells
// whether a command is on this machine.
func (m Module) AsksSudo(goos string, uninstall bool, found func(string) bool) bool {
	if m.Root || m.Sudo == "all" || m.Sudo == "linux" && goos == "linux" {
		return true
	}
	if uninstall {
		return false
	}
	if goos == "darwin" {
		// The scripts install a missing Homebrew first, and its installer calls sudo.
		return (m.Sudo != "" || len(m.SudoUnlessFound) > 0) && !found("brew")
	}
	for _, cmd := range m.SudoUnlessFound {
		if !found(cmd) {
			return true
		}
	}
	return false
}

// AnyNeeds reports whether one of the items asks the user for the given input.
func AnyNeeds(mods []Module, input string) bool {
	return slices.ContainsFunc(mods, func(m Module) bool { return slices.Contains(m.Inputs, input) })
}

// Subsections returns the groups of the installations, in the order of their first items.
func Subsections(mods []Module) []string {
	var subs []string
	for _, m := range mods {
		if m.Category == "installation" && !slices.Contains(subs, m.Subsection) {
			subs = append(subs, m.Subsection)
		}
	}
	return subs
}

// ScriptGroup represents a single script invocation with merged components.
type ScriptGroup struct {
	Script     string
	Components []string
	Label      string
	Root       bool
	Webhook    bool
	Labels     []string // menu names of the merged modules
}

// GroupByScript merges selected modules that share the same script path.
func GroupByScript(selected []Module) []ScriptGroup {
	seen := map[string]int{}
	var groups []ScriptGroup
	for _, m := range selected {
		if at, ok := seen[m.Script]; ok && m.Component != "" {
			groups[at].Components = append(groups[at].Components, m.Component)
			groups[at].Labels = append(groups[at].Labels, m.Label)
			continue
		}
		seen[m.Script] = len(groups)
		g := ScriptGroup{Script: m.Script, Label: m.Label, Root: m.Root, Webhook: slices.Contains(m.Inputs, InputWebhook), Labels: []string{m.Label}}
		if m.Component != "" {
			g.Components = []string{m.Component}
		}
		groups = append(groups, g)
	}
	return groups
}
