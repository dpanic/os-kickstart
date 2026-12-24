package tui

import (
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	tea "github.com/charmbracelet/bubbletea"
)

// Run shows the menu, runs what was picked and returns the exit code of the program.
// It is the only place that handles signals. The results are printed to out.
func Run(cfg Config, out io.Writer, opts ...tea.ProgramOption) int {
	m := New(cfg)
	p := tea.NewProgram(m, append([]tea.ProgramOption{tea.WithAltScreen(), tea.WithoutSignalHandler()}, opts...)...)
	m.job.send = p.Send

	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		for range sigs {
			p.Send(stopMsg{})
		}
	}()

	_, err := p.Run()
	// A closed terminal ends the UI on its own, so a script may still run here.
	m.job.close()
	m.job.report(out)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		return max(m.job.exitCode(), exitFailed)
	}
	return m.job.exitCode()
}
