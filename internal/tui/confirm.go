package tui

import (
	"fmt"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

type confirmModel struct {
	names []string
	mode  engine.Mode
	width int
	sent  bool // confirmed; more keys must not start a second run
}

func newConfirmModel(selected []modules.Module, m engine.Mode, width int) confirmModel {
	names := make([]string, len(selected))
	for i, mod := range selected {
		names[i] = mod.Label
	}
	return confirmModel{names: names, mode: m, width: width}
}

func (m confirmModel) Init() tea.Cmd { return nil }

func (m confirmModel) Update(msg tea.Msg) (confirmModel, tea.Cmd) {
	if m.sent {
		return m, nil
	}
	switch msg := msg.(type) {
	case tea.KeyMsg:
		switch msg.String() {
		case "y", "Y", "enter":
			m.sent = true
			return m, func() tea.Msg { return confirmMsg{} }
		case "n", "N", "esc":
			return m, func() tea.Msg { return switchScreenMsg{to: screenMenu} }
		}
	}
	return m, nil
}

func (m confirmModel) View() string {
	var b strings.Builder

	titleStyle := lipgloss.NewStyle().Bold(true).Foreground(ColorAccent)
	b.WriteString(titleStyle.Render("  Confirm") + "\n\n")

	warnStyle := lipgloss.NewStyle().Bold(true).Foreground(ColorWarn)
	msg := fmt.Sprintf("  Run %d module(s) in %s mode?", len(m.names), m.mode.String())
	b.WriteString(warnStyle.Render(msg) + "\n\n")

	w := m.width
	if w <= 0 {
		w = 80
	}
	b.WriteString(lipgloss.NewStyle().PaddingLeft(2).Width(w).Render(strings.Join(m.names, ", ")) + "\n\n")

	if m.sent {
		b.WriteString(MutedStyle.Render("  starting..."))
	} else {
		b.WriteString(MutedStyle.Render("  y/enter confirm • n/esc cancel"))
	}

	return b.String()
}
