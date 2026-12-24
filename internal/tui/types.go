package tui

import "github.com/dpanic/os-kickstart/internal/modules"

// screen represents which TUI screen is active.
type screen int

const (
	screenBanner screen = iota
	screenMenu
	screenMode
	screenGitInfo
	screenConfirm
	screenExecutor
	screenSummary
)

// mode represents the operation mode.
type mode int

const (
	modeInstall mode = iota
	modeUpdate
	modeUninstall
)

func (m mode) String() string {
	switch m {
	case modeInstall:
		return "install"
	case modeUpdate:
		return "update"
	case modeUninstall:
		return "uninstall"
	}
	return ""
}

// Flag returns the CLI flag for the mode.
func (m mode) Flag() string {
	switch m {
	case modeUpdate:
		return "--update"
	case modeUninstall:
		return "--uninstall"
	}
	return ""
}

// Shared messages between screens.

type switchScreenMsg struct{ to screen }

type selectedModulesMsg struct{ modules []modules.Module }

type selectedModeMsg struct{ mode mode }

type userInfoMsg struct {
	name    string
	email   string
	webhook string
}

type confirmMsg struct{}

// sudoCheckedMsg tells whether sudo works without asking for a password.
type sudoCheckedMsg struct{ ready bool }

// sudoPromptedMsg carries the outcome of asking for the password.
type sudoPromptedMsg struct{ err error }

// stopMsg asks to stop the running script, if any, and to quit.
type stopMsg struct{}

type scriptOutputMsg struct {
	module string
	line   string
}

type scriptDoneMsg struct{ result scriptResult }

type allDoneMsg struct{}
