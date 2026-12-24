package tui

import (
	"os"
	"slices"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/dpanic/os-kickstart/v2/internal/detect"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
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

// shipped returns the items that Linux on amd64 gets.
func shipped(t *testing.T) []modules.Module {
	t.Helper()
	all, err := modules.Load(os.DirFS("../.."))
	if err != nil {
		t.Fatal(err)
	}
	return modules.ForMachine(all, "linux", "amd64")
}

// menuAfter returns the Linux menu after typing filter and then pressing keys.
func menuAfter(t *testing.T, filter string, keys ...string) menuModel {
	t.Helper()
	m := newMenuModel(shipped(t))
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
		if got := ids(menuAfter(t, tc.filter, keys...).getSelected()); got != tc.want {
			t.Errorf("filter %q, keys %s: selected %q, want %q", tc.filter, tc.keys, got, tc.want)
		}
	}
}

func TestMenu_CtrlAKeepsWhatTheFilterHides(t *testing.T) {
	t.Parallel()
	m := menuAfter(t, "neovim", "ctrl+a", "esc", "/", "z", "s", "h", "enter", "ctrl+a", "ctrl+a")
	if got := ids(m.getSelected()); got != "neovim" {
		t.Errorf("selected %q, want neovim", got)
	}
}

func TestMenu_FilterWithoutAMatch(t *testing.T) {
	t.Parallel()
	view := menuAfter(t, "no such module").View()
	if !strings.Contains(view, `No module matches "no such module"`) {
		t.Error("the screen does not say that nothing matches")
	}
	if strings.Contains(view, "GNOME Optimize") {
		t.Error("the screen lists modules that do not match")
	}
}

func TestMenu_CursorStaysOnScreen(t *testing.T) {
	t.Parallel()
	m := menuAfter(t, "", "up") // around the start, to the last module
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

func TestMenu_ShowsTheState(t *testing.T) {
	t.Parallel()
	mods := []modules.Module{{ID: "a"}, {ID: "b"}, {ID: "c"}, {ID: "d"}}
	for i := range mods {
		mods[i].Category = "optimization"
	}
	m, _ := newMenuModel(mods).Update(checksDoneMsg{states: []detect.State{
		{Installed: true, Version: "1.2.3", Latest: "1.3.0"}, {Installed: true, Version: "1.2.3"}, {Installed: true}, {},
	}})
	var got []string
	for _, item := range m.items {
		if !item.separator {
			got = append(got, item.Status)
		}
	}
	if want := []string{"[update 1.2.3 → 1.3.0]", "[installed 1.2.3]", "[installed]", ""}; !slices.Equal(got, want) {
		t.Errorf("got %q, want %q", got, want)
	}
}
