package tui

import (
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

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

// Shared messages between screens.

type switchScreenMsg struct{ to screen }

type selectedModulesMsg struct{ modules []modules.Module }

type selectedModeMsg struct{ mode engine.Mode }

type userInfoMsg struct{ inputs engine.Inputs }

type confirmMsg struct{}

// sudoCheckedMsg tells whether sudo works without asking for a password.
type sudoCheckedMsg struct{ ready bool }

// sudoPromptedMsg carries the outcome of asking for the password.
type sudoPromptedMsg struct{ err error }

// stopMsg asks to stop the running script, if any, and to quit.
type stopMsg struct{}

// allDoneMsg says that the engine has nothing more to do.
type allDoneMsg struct{}
