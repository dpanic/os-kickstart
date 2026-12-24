package tui

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/bubbles/progress"
	"github.com/charmbracelet/bubbles/spinner"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"github.com/dpanic/os-kickstart/internal/modules"
	"github.com/dpanic/os-kickstart/internal/runner"
)

const (
	maxOutputLines = 5
	maxOutputWidth = 80
)

// scriptNeedsWebhookArg reports whether the module script takes the
// webhook URL as its first positional argument. Keep in sync with
// modules.NeedsWebhook in internal/modules/registry.go.
func scriptNeedsWebhookArg(script string) bool {
	switch script {
	case "apparmor/setup.sh", "apparmor/monitor.sh", "usb/monitor.sh":
		return true
	}
	return false
}

type executorModel struct {
	groups   []modules.ScriptGroup
	results  []scriptResult
	current  int
	output   []string // last N lines of current script
	spinner  spinner.Model
	progress progress.Model
	stopping bool // no further script starts

	// Execution context
	job        *job
	mode       mode
	env        map[string]string
	webhookURL string
}

func newExecutorModel(
	j *job,
	m mode,
	env map[string]string,
	webhookURL string,
) executorModel {
	s := spinner.New()
	s.Spinner = spinner.Dot
	s.Style = lipgloss.NewStyle().Foreground(ColorAccent)

	p := progress.New(progress.WithDefaultGradient())

	return executorModel{
		groups:     j.groups,
		spinner:    s,
		progress:   p,
		job:        j,
		mode:       m,
		env:        env,
		webhookURL: webhookURL,
	}
}

func (m executorModel) Init() tea.Cmd {
	if len(m.groups) == 0 {
		return func() tea.Msg { return allDoneMsg{} }
	}
	return tea.Batch(m.spinner.Tick, m.runCurrent())
}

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

	case scriptOutputMsg:
		m.output = append(m.output, msg.line)
		if len(m.output) > maxOutputLines {
			m.output = m.output[len(m.output)-maxOutputLines:]
		}
		return m, nil

	case scriptDoneMsg:
		m.results = append(m.results, msg.result)
		m.current++
		m.output = nil

		if m.stopping || m.current >= len(m.groups) {
			return m, func() tea.Msg { return allDoneMsg{} }
		}
		return m, m.runCurrent()

	case tea.WindowSizeMsg:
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

	for i, g := range m.groups {
		var icon string
		var labelStyle lipgloss.Style

		switch {
		case i < m.current:
			if m.results[i].ok() {
				icon = OKStyle.Render("  \u2713 ")
			} else {
				icon = ErrorStyle.Render("  \u2717 ")
			}
			labelStyle = lipgloss.NewStyle()
		case i == m.current:
			icon = "  " + m.spinner.View() + " "
			labelStyle = lipgloss.NewStyle().Bold(true)
		default:
			icon = MutedStyle.Render("  \u25CB ")
			labelStyle = MutedStyle
		}

		label := g.Label
		if len(g.Components) > 1 {
			label = g.Label + " +" + fmt.Sprintf("%d", len(g.Components)-1)
		}

		b.WriteString(icon + labelStyle.Render(label) + "\n")

		// Show live output for current script
		if i == m.current && len(m.output) > 0 {
			for _, line := range m.output {
				b.WriteString(MutedStyle.Render("    \u2502 "+truncate(line, maxOutputWidth)) + "\n")
			}
		}
	}

	// Progress bar
	total := len(m.groups)
	pct := 0.0
	if total > 0 {
		pct = float64(m.current) / float64(total)
	}
	b.WriteString("\n  " + m.progress.ViewAs(pct))
	b.WriteString(MutedStyle.Render(fmt.Sprintf("  %d/%d", m.current, total)))

	return b.String()
}

func (m executorModel) runCurrent() tea.Cmd {
	if m.current >= len(m.groups) {
		return nil
	}

	g := m.groups[m.current]
	j := m.job
	params := runner.Params{
		TmpDir:     j.tmpDir,
		Script:     g.Script,
		Components: g.Components,
		Mode:       m.mode.Flag(),
		Env:        m.env,
		LogDir:     j.logDir,
		Sudo:       g.NeedsSudo,
		OnLine:     func(line string) { j.send(scriptOutputMsg{module: g.Script, line: line}) },
	}
	// Webhook-requiring scripts: URL is passed as the first positional arg.
	if scriptNeedsWebhookArg(g.Script) && m.webhookURL != "" && m.mode != modeUninstall {
		params.Components = []string{m.webhookURL}
	}

	return func() tea.Msg { return scriptDoneMsg{result: j.run(g, params)} }
}

// truncate shortens a line to max characters.
func truncate(line string, max int) string {
	r := []rune(line)
	if len(r) <= max {
		return line
	}
	return string(r[:max-3]) + "..."
}
