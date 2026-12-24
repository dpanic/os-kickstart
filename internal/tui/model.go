package tui

import (
	"fmt"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/sudo"
)

// Config holds parameters passed from main.go.
type Config struct {
	Engine  engine.Config
	Modules []modules.Module // the items on the menu
}

// job is the run behind the menu. The model is copied on every update, so this is a pointer.
type job struct {
	*engine.Run
	send func(tea.Msg)
}

// Model is the root Bubble Tea model.
type Model struct {
	config Config
	screen screen
	width  int
	height int

	// Screen models
	banner   bannerModel
	menu     menuModel
	mode     modeModel
	gitInfo  gitInfoModel
	confirm  confirmModel
	executor executorModel
	summary  summaryModel

	// Shared state
	selectedModules []modules.Module
	selectedMode    engine.Mode
	inputs          engine.Inputs
	job             *job
}

// New creates a new root Model.
func New(cfg Config) Model {
	return Model{
		config: cfg,
		screen: screenMenu,
		menu:   newMenuModel(cfg.Modules),
		mode:   newModeModel(),
		job:    &job{Run: engine.New(cfg.Engine), send: func(tea.Msg) {}},
	}
}

// Init returns the initial command for the program.
func (m Model) Init() tea.Cmd {
	return m.menu.Init()
}

// Update handles messages and routes them to the active screen.
func (m Model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width = msg.Width
		m.height = msg.Height
		m.confirm.width, m.summary.width, m.summary.height = msg.Width, msg.Width, msg.Height
		// Fall through — let active screen also handle window size

	case tea.KeyMsg:
		if msg.String() == "ctrl+c" {
			return m.stop()
		}

	case stopMsg:
		return m.stop()
	}

	// Route to active screen
	var cmd tea.Cmd
	switch m.screen {
	case screenBanner:
		m.banner, cmd = m.banner.Update(msg)
	case screenMenu:
		m.menu, cmd = m.menu.Update(msg)
	case screenMode:
		m.mode, cmd = m.mode.Update(msg)
	case screenGitInfo:
		m.gitInfo, cmd = m.gitInfo.Update(msg)
	case screenConfirm:
		m.confirm, cmd = m.confirm.Update(msg)
	case screenExecutor:
		m.executor, cmd = m.executor.Update(msg)
	case screenSummary:
		m.summary, cmd = m.summary.Update(msg)
	}

	// Handle screen transition messages
	switch msg := msg.(type) {
	case switchScreenMsg:
		m.screen = msg.to
		return m, m.initScreen(msg.to)

	case selectedModulesMsg:
		m.selectedModules = msg.modules
		m.screen = screenMode
		return m, m.mode.Init()

	case selectedModeMsg:
		m.selectedMode = msg.mode
		showUserInfo := modules.AnyNeeds(m.selectedModules, modules.InputGitIdentity)
		showWebhook := modules.AnyNeeds(m.selectedModules, modules.InputWebhook)
		if msg.mode == engine.Uninstall || !showUserInfo && !showWebhook {
			return m.askToConfirm()
		}
		m.gitInfo = newGitInfoModel(showUserInfo, showWebhook)
		m.screen = screenGitInfo
		return m, m.gitInfo.Init()

	case userInfoMsg:
		m.inputs = msg.inputs
		return m.askToConfirm()

	case confirmMsg:
		m.job.Plan(m.selectedModules, m.selectedMode, m.inputs)
		if len(m.config.Engine.AskSudo(m.selectedModules, m.selectedMode)) == 0 {
			return m.start()
		}
		return m, func() tea.Msg { return sudoCheckedMsg{ready: sudo.Ready()} }

	case sudoCheckedMsg:
		if msg.ready {
			return m.start()
		}
		return m, tea.Exec(&sudo.Prompt{}, func(err error) tea.Msg { return sudoPromptedMsg{err: err} })

	case sudoPromptedMsg:
		if msg.err != nil {
			return m.fail(fmt.Errorf("%w. These modules need it: %s", msg.err, strings.Join(m.config.Engine.AskSudo(m.selectedModules, m.selectedMode), ", ")))
		}
		return m.start()

	case allDoneMsg:
		m.job.Close()
		if m.executor.stopping {
			return m, tea.Quit
		}
		if err := m.job.Err(); err != nil {
			return m.fail(err)
		}
		m.summary = summaryModel{results: m.job.Results(), logDir: m.job.LogDir(), width: m.width, height: m.height}
		m.screen = screenSummary
		return m, m.summary.Init()
	}

	return m, cmd
}

func (m Model) askToConfirm() (tea.Model, tea.Cmd) {
	m.confirm = newConfirmModel(m.selectedModules, m.selectedMode, m.width)
	m.screen = screenConfirm
	return m, m.confirm.Init()
}

func (m Model) start() (tea.Model, tea.Cmd) {
	m.executor = newExecutorModel(m.job.Items(), m.height)
	m.screen = screenExecutor
	return m, tea.Batch(m.executor.Init(), func() tea.Msg {
		m.job.Do(func(e engine.Event) { m.job.send(e) })
		return allDoneMsg{}
	})
}

// fail shows why nothing was started.
func (m Model) fail(err error) (tea.Model, tea.Cmd) {
	m.job.Fail(err)
	m.summary = summaryModel{err: err, width: m.width}
	m.screen = screenSummary
	return m, m.summary.Init()
}

// stop quits, after the running script has ended if there is one.
func (m Model) stop() (tea.Model, tea.Cmd) {
	if m.screen != screenExecutor {
		return m, tea.Quit
	}
	m.executor.stopping = true
	m.job.Stop()
	return m, nil
}

// View renders the active screen.
func (m Model) View() string {
	switch m.screen {
	case screenBanner:
		return m.banner.View()
	case screenMenu:
		return m.menu.View()
	case screenMode:
		return m.mode.View()
	case screenGitInfo:
		return m.gitInfo.View()
	case screenConfirm:
		return m.confirm.View()
	case screenExecutor:
		return m.executor.View()
	case screenSummary:
		return m.summary.View()
	}
	return ""
}

func (m Model) initScreen(s screen) tea.Cmd {
	switch s {
	case screenBanner:
		return m.banner.Init()
	case screenMenu:
		return m.menu.Init()
	case screenMode:
		return m.mode.Init()
	case screenGitInfo:
		return m.gitInfo.Init()
	case screenConfirm:
		return m.confirm.Init()
	case screenExecutor:
		return m.executor.Init()
	case screenSummary:
		return m.summary.Init()
	}
	return nil
}
