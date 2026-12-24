package tui

import (
	"fmt"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

type summaryModel struct {
	results []scriptResult
	err     error // why nothing was started
	logDir  string
	width   int
}

func (m summaryModel) Init() tea.Cmd { return nil }

func (m summaryModel) Update(msg tea.Msg) (summaryModel, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.KeyMsg:
		switch msg.String() {
		case "q", "enter":
			return m, tea.Quit
		}
	}
	return m, nil
}

func (m summaryModel) View() string {
	var b strings.Builder

	titleStyle := lipgloss.NewStyle().Bold(true).Foreground(ColorAccent)
	b.WriteString(titleStyle.Render("  Results") + "\n\n")

	succeeded := 0
	for _, r := range m.results {
		icon, style := ErrorStyle.Render("  ✗"), ErrorStyle
		if r.ok() {
			icon, style = OKStyle.Render("  ✓"), OKStyle
			succeeded++
		}
		duration := MutedStyle.Render(fmt.Sprintf("(%s)", r.Duration.Round(100*time.Millisecond)))
		b.WriteString(fmt.Sprintf("%s %s  %s  %s\n", icon, r.Module, m.wrap(style, r.status()), duration))
		if r.ok() {
			continue
		}
		b.WriteString(m.wrap(MutedStyle, "    modules: "+strings.Join(r.labels, ", ")) + "\n")
		if r.LogFile != "" {
			b.WriteString(MutedStyle.Render("    log: "+r.LogFile) + "\n")
		}
	}
	b.WriteString("\n")

	failed := len(m.results) - succeeded
	switch {
	case m.err != nil:
		b.WriteString(m.wrap(ErrorStyle, "  Nothing was started: "+m.err.Error()))
	case len(m.results) == 0:
		b.WriteString(ErrorStyle.Render("  Nothing was run"))
	case failed > 0:
		b.WriteString(ErrorStyle.Render(fmt.Sprintf("  %d succeeded, %d failed", succeeded, failed)))
	default:
		b.WriteString(OKStyle.Render(fmt.Sprintf("  %d succeeded", succeeded)))
	}
	if m.logDir != "" {
		b.WriteString("\n" + MutedStyle.Render("  logs: "+m.logDir))
	}

	b.WriteString("\n\n" + MutedStyle.Render("  q/enter to exit"))

	return b.String()
}

// wrap breaks a text that is wider than the screen, which would cut its end off.
func (m summaryModel) wrap(style lipgloss.Style, text string) string {
	if m.width > 0 && lipgloss.Width(text) > m.width {
		style = style.Width(m.width)
	}
	return style.Render(text)
}
