package tui

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/bubbles/progress"
	"github.com/charmbracelet/bubbles/spinner"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

const (
	maxOutputLines = 5
	maxOutputWidth = 80
)

// executorModel shows a run while the engine works.
type executorModel struct {
	items    []modules.Module
	results  []engine.Result
	output   []string // last N lines of the current script
	spinner  spinner.Model
	progress progress.Model
	height   int
	stopping bool // no further script starts
}

func newExecutorModel(items []modules.Module, height int) executorModel {
	s := spinner.New()
	s.Spinner = spinner.Dot
	s.Style = lipgloss.NewStyle().Foreground(ColorAccent)

	return executorModel{items: items, spinner: s, progress: progress.New(progress.WithDefaultGradient()), height: height}
}

func (m executorModel) Init() tea.Cmd { return m.spinner.Tick }

func (m executorModel) Update(msg tea.Msg) (executorModel, tea.Cmd) {
	switch msg := msg.(type) {
	case spinner.TickMsg:
		var cmd tea.Cmd
		m.spinner, cmd = m.spinner.Update(msg)
		return m, cmd

	case progress.FrameMsg:
		model, cmd := m.progress.Update(msg)
		m.progress = model.(progress.Model)
		return m, cmd

	case engine.Event:
		switch {
		case msg.Result != nil:
			m.results = append(m.results, *msg.Result)
			m.output = nil
		case !msg.Begins:
			m.output = append(m.output, msg.Line)
			if len(m.output) > maxOutputLines {
				m.output = m.output[len(m.output)-maxOutputLines:]
			}
		}
		return m, nil

	case tea.WindowSizeMsg:
		m.height = msg.Height
		m.progress.Width = msg.Width - 10
		if m.progress.Width < 20 {
			m.progress.Width = 20
		}
		return m, nil
	}

	return m, nil
}

func (m executorModel) View() string {
	var b strings.Builder

	titleStyle := lipgloss.NewStyle().Bold(true).Foreground(ColorAccent)
	title := "  Running scripts..."
	if m.stopping {
		title = "  Stopping, waiting for the script to end..."
	}
	b.WriteString(titleStyle.Render(title) + "\n\n")

	current := len(m.results)
	first, end := window(len(m.items), current, m.height-maxOutputLines-5)
	for i := first; i < end; i++ {
		var icon string
		var labelStyle lipgloss.Style

		switch {
		case i < current:
			icon = resultIcon(m.results[i]) + " "
			labelStyle = lipgloss.NewStyle()
		case i == current:
			icon = "  " + m.spinner.View() + " "
			labelStyle = lipgloss.NewStyle().Bold(true)
		default:
			icon = MutedStyle.Render("  \u25CB ")
			labelStyle = MutedStyle
		}
		b.WriteString(icon + labelStyle.Render(m.items[i].Label) + "\n")

		// Show live output for current script
		if i == current {
			for _, line := range m.output {
				b.WriteString(MutedStyle.Render("    \u2502 "+truncate(line, maxOutputWidth)) + "\n")
			}
		}
	}

	// Progress bar
	total := len(m.items)
	pct := 0.0
	if total > 0 {
		pct = float64(current) / float64(total)
	}
	b.WriteString("\n  " + m.progress.ViewAs(pct))
	b.WriteString(MutedStyle.Render(fmt.Sprintf("  %d/%d", current, total)))

	return b.String()
}

// window returns which of n rows to show when there is room for some of them, with the row at in
// the middle. The terminal would cut off the top, whatever is there.
func window(n, at, room int) (first, end int) {
	if room < 1 || n <= room {
		return 0, n
	}
	first = min(max(at-room/2, 0), n-room)
	return first, first + room
}

func resultIcon(r engine.Result) string {
	switch {
	case r.OK():
		return OKStyle.Render("  \u2713")
	case r.Refused():
		return WarnStyle.Render("  !")
	}
	return ErrorStyle.Render("  \u2717")
}

// truncate shortens a line to max characters.
func truncate(line string, max int) string {
	r := []rune(line)
	if len(r) <= max {
		return line
	}
	return string(r[:max-3]) + "..."
}
