package tui

import (
	"fmt"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
)

type summaryModel struct {
	results []engine.Result
	err     error // why nothing was started
	logDir  string
	width   int
	height  int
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

	succeeded, refused := 0, 0
	var good, bad strings.Builder
	for _, r := range m.results {
		style, to := ErrorStyle, &bad
		switch {
		case r.OK():
			style, to = OKStyle, &good
			succeeded++
		case r.Refused():
			style = WarnStyle
			refused++
		}
		duration := MutedStyle.Render(fmt.Sprintf("(%s)", r.Duration.Round(100*time.Millisecond)))
		fmt.Fprintf(to, "%s %s  %s  %s\n", resultIcon(r), r.Item.Label, m.wrap(style, r.Status()), duration)
		if r.Reason != "" {
			to.WriteString(m.wrap(MutedStyle, "    "+r.Reason) + "\n")
		}
		if r.Log != "" && !r.OK() {
			to.WriteString(MutedStyle.Render("    log: "+r.Log) + "\n")
		}
	}
	// The terminal would cut off the top of a long list; the full one is printed after the menu closes.
	if m.height == 0 || succeeded+strings.Count(bad.String(), "\n")+8 <= m.height {
		b.WriteString(good.String())
	}
	b.WriteString(bad.String() + "\n")

	counts := fmt.Sprintf("  %d succeeded", succeeded)
	failed := len(m.results) - succeeded - refused
	if failed > 0 {
		counts += fmt.Sprintf(", %d failed", failed)
	}
	if refused > 0 {
		counts += fmt.Sprintf(", %d refused", refused)
	}
	switch {
	case m.err != nil:
		b.WriteString(m.wrap(ErrorStyle, "  Nothing was started: "+m.err.Error()))
	case len(m.results) == 0:
		b.WriteString(ErrorStyle.Render("  Nothing was run"))
	case failed > 0:
		b.WriteString(ErrorStyle.Render(counts))
	case refused > 0:
		b.WriteString(WarnStyle.Render(counts))
	default:
		b.WriteString(OKStyle.Render(counts))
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
