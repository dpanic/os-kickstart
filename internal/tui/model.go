package tui

import (
	"fmt"
	"io/fs"
	"runtime"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/dpanic/os-kickstart/internal/modules"
	"github.com/dpanic/os-kickstart/internal/sudo"
)

// Config holds parameters passed from main.go.
type Config struct {
	Assets  fs.FS
	Version string
	Commit  string

	modules []modules.Module // instead of the registry, for tests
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
	selectedMode    mode
	userName        string
	userEmail       string
	webhookURL      string
	job             *job
}

// New creates a new root Model.
func New(cfg Config) Model {
	mods := cfg.modules
	if mods == nil {
		mods = modules.ForMachine(runtime.GOOS, runtime.GOARCH)
	}
	return Model{
		config: cfg,
		screen: screenMenu,
		menu:   newMenuModel(mods),
		mode:   newModeModel(),
		job:    newJob(),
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
		m.confirm.width, m.summary.width = msg.Width, msg.Width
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
		showUserInfo := modules.NeedsUserInfo(m.selectedModules)
		showWebhook := modules.NeedsWebhook(m.selectedModules)
		if msg.mode == modeUninstall || !showUserInfo && !showWebhook {
			return m.askToConfirm()
		}
		m.gitInfo = newGitInfoModel(showUserInfo, showWebhook)
		m.screen = screenGitInfo
		return m, m.gitInfo.Init()

	case userInfoMsg:
		m.userName = msg.name
		m.userEmail = msg.email
		m.webhookURL = msg.webhook
		return m.askToConfirm()

	case confirmMsg:
		m.job.groups = modules.GroupByScript(m.selectedModules)
		if len(m.sudoModules()) == 0 {
			return m.start()
		}
		return m, func() tea.Msg { return sudoCheckedMsg{ready: sudo.Ready()} }

	case sudoCheckedMsg:
		if msg.ready {
			return m.startWithSudo()
		}
		return m, tea.Exec(&sudo.Prompt{}, func(err error) tea.Msg { return sudoPromptedMsg{err: err} })

	case sudoPromptedMsg:
		if msg.err != nil {
			return m.fail(fmt.Errorf("%w. These modules need it: %s", msg.err, strings.Join(m.sudoModules(), ", ")))
		}
		return m.startWithSudo()

	case allDoneMsg:
		m.job.close()
		if m.executor.stopping {
			return m, tea.Quit
		}
		m.summary = summaryModel{results: m.executor.results, logDir: m.job.logDir, width: m.width}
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

// sudoModules returns the names of the picked modules that lead to a call of sudo.
func (m Model) sudoModules() []string {
	var names []string
	for _, mod := range m.selectedModules {
		if mod.AsksSudo(runtime.GOOS, m.selectedMode == modeUninstall, isInstalled) {
			names = append(names, mod.Label)
		}
	}
	return names
}

func (m Model) startWithSudo() (tea.Model, tea.Cmd) {
	go sudo.KeepAlive(m.job.ctx)
	return m.start()
}

func (m Model) start() (tea.Model, tea.Cmd) {
	if err := m.job.prepare(m.config.Assets); err != nil {
		return m.fail(err)
	}
	env := map[string]string{
		"KICKSTART_USER_NAME":  m.userName,
		"KICKSTART_USER_EMAIL": m.userEmail,
	}
	m.executor = newExecutorModel(m.job, m.selectedMode, env, m.webhookURL)
	m.screen = screenExecutor
	return m, m.executor.Init()
}

// fail shows why nothing was started.
func (m Model) fail(err error) (tea.Model, tea.Cmd) {
	m.job.err = err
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
	m.job.cancel()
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
