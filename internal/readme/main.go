// Command readme writes the tables of the items into README.md, from their definitions.
// `go generate` runs it in the root of the repository.
package main

import (
	"fmt"
	"os"
	"strings"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

const (
	file  = "README.md"
	begin = "<!-- items: written by `go generate` from modules/*/module.json -->\n"
	end   = "<!-- end of items -->\n"
)

func main() {
	if err := run("."); err != nil {
		fmt.Fprintf(os.Stderr, "readme: %v\n", err)
		os.Exit(1)
	}
}

func run(root string) error {
	path := root + "/" + file
	old, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	items, err := modules.Load(os.DirFS(root))
	if err != nil {
		return err
	}
	text, err := update(string(old), items)
	if err != nil {
		return err
	}
	return os.WriteFile(path, []byte(text), 0o644)
}

// update replaces what is between the two markers.
func update(text string, items []modules.Module) (string, error) {
	before, rest, found := strings.Cut(text, begin)
	_, after, closed := strings.Cut(rest, end)
	if !found || !closed {
		return "", fmt.Errorf("%s has no lines %q and %q", file, strings.TrimSpace(begin), strings.TrimSpace(end))
	}
	return before + begin + tables(items) + end + after, nil
}

func tables(items []modules.Module) string {
	var b strings.Builder
	for _, t := range []struct{ title, category string }{{"Tools", "installation"}, {"System", "optimization"}} {
		var rows []modules.Module
		onlyLinux := true
		for _, m := range items {
			if m.Category == t.category {
				rows = append(rows, m)
				onlyLinux = onlyLinux && m.OS == "linux"
			}
		}
		where := "Linux and macOS, unless noted"
		if onlyLinux {
			where = "Linux"
		}
		fmt.Fprintf(&b, "\n**%s** (%s)\n\n| Item | Name for commands | What it does |\n|---|---|---|\n", t.title, where)
		for _, m := range rows {
			fmt.Fprintf(&b, "| %s | `%s` | %s%s |\n", m.Label, m.ID, m.Readme, note(m, onlyLinux))
		}
	}
	return b.String() + "\n"
}

// note says where an item is not available.
func note(m modules.Module, onlyLinux bool) string {
	var limits []string
	switch {
	case m.OS == "linux" && !onlyLinux:
		limits = append(limits, "Linux")
	case m.OS == "darwin":
		limits = append(limits, "macOS")
	}
	if m.Arch != "" {
		limits = append(limits, "only "+m.Arch)
	}
	if len(limits) == 0 {
		return ""
	}
	return " *(" + strings.Join(limits, ", ") + ")*"
}
