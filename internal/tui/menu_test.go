package tui

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/dpanic/os-kickstart/internal/modules"
)

func key(s string) tea.KeyMsg {
	switch s {
	case "enter":
		return tea.KeyMsg{Type: tea.KeyEnter}
	case "esc":
		return tea.KeyMsg{Type: tea.KeyEsc}
	case "up":
		return tea.KeyMsg{Type: tea.KeyUp}
	case "down":
		return tea.KeyMsg{Type: tea.KeyDown}
	case "ctrl+a":
		return tea.KeyMsg{Type: tea.KeyCtrlA}
	case "ctrl+c":
		return tea.KeyMsg{Type: tea.KeyCtrlC}
	case " ":
		return tea.KeyMsg{Type: tea.KeySpace, Runes: []rune{' '}}
	}
	return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(s)}
}

// menuAfter returns the Linux menu after typing filter and then pressing keys.
func menuAfter(filter string, keys ...string) menuModel {
	m := newMenuModel(modules.ForOS("linux"))
	m, _ = m.Update(key("/"))
	for _, r := range filter {
		m, _ = m.Update(key(string(r)))
	}
	m, _ = m.Update(key("enter"))
	for _, k := range keys {
		m, _ = m.Update(key(k))
	}
	return m
}

func ids(mods []modules.Module) string {
	var out []string
	for _, m := range mods {
		out = append(out, m.ID)
	}
	return strings.Join(out, " ")
}

func TestMenu_KeysActOnlyOnTheFilteredRows(t *testing.T) {
	t.Parallel()
	const neovim, zsh = "neovim", "shell-zsh shell-autosuggestions shell-syntax-hl"
	for _, tc := range []struct {
		filter string
		keys   string
		want   string
	}{
		{"neovim", "ctrl+a", neovim},
		{"neovim", "down,space", neovim},
		{"neovim", "up,space", neovim},
		{"zsh", "ctrl+a", zsh},
		{"zsh", "down,space", "shell-autosuggestions"},
		{"zsh", "up,space", "shell-syntax-hl"},
		{"zsh", "down,down,down,space", "shell-zsh"},
		{"zsh", "ctrl+a,ctrl+a", ""},
		{"no such module", "ctrl+a", ""},
		{"no such module", "down,space", ""},
	} {
		keys := strings.Split(strings.ReplaceAll(tc.keys, "space", " "), ",")
		if got := ids(menuAfter(tc.filter, keys...).getSelected()); got != tc.want {
			t.Errorf("filter %q, keys %s: selected %q, want %q", tc.filter, tc.keys, got, tc.want)
		}
	}
}

func TestMenu_CtrlAKeepsWhatTheFilterHides(t *testing.T) {
	t.Parallel()
	m := menuAfter("neovim", "ctrl+a", "esc", "/", "z", "s", "h", "enter", "ctrl+a", "ctrl+a")
	if got := ids(m.getSelected()); got != "neovim" {
		t.Errorf("selected %q, want neovim", got)
	}
}

func TestMenu_FilterWithoutAMatch(t *testing.T) {
	t.Parallel()
	view := menuAfter("no such module").View()
	if !strings.Contains(view, `No module matches "no such module"`) {
		t.Error("the screen does not say that nothing matches")
	}
	if strings.Contains(view, "GNOME Optimize") {
		t.Error("the screen lists modules that do not match")
	}
}

func TestMenu_CursorStaysOnScreen(t *testing.T) {
	t.Parallel()
	m := menuAfter("", "up") // around the start, to the last module
	last := m.items[m.cursor].module.Label
	if !strings.Contains(m.View(), last) {
		t.Errorf("%s has the cursor but is not on the screen", last)
	}
	for _, k := range []string{"/", "z", "s", "h"} {
		m, _ = m.Update(key(k))
	}
	if !strings.Contains(m.View(), "zsh + oh-my-zsh") {
		t.Error("the list is scrolled past the matches")
	}
}

func TestIsApplied(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	template, err := os.ReadFile("../../modules/shell/gitconfig.template")
	if err != nil {
		t.Fatal(err)
	}
	var git modules.Module
	for _, m := range modules.AllModules() {
		if m.ID == "shell-git" {
			git = m
		}
	}
	for name, tc := range map[string]struct {
		config string
		want   bool
	}{
		"the user's own": {"[user]\n\tname = A\n[http]\n\tpostBuffer = 1048576000\n", false},
		"the template":   {string(template), true},
	} {
		if err := os.WriteFile(filepath.Join(home, ".gitconfig"), []byte(tc.config), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := isApplied(git); got != tc.want {
			t.Errorf("%s: applied = %v, want %v", name, got, tc.want)
		}
	}
}
