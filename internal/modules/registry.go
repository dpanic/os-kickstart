package modules

// Module describes a selectable item in the TUI menu.
type Module struct {
	ID                string   // unique key, e.g. "kernel-sysctl"
	Script            string   // relative path, e.g. "kernel/optimize.sh"
	Components        []string // sub-components or nil for standalone
	Label             string   // display name in menu
	Description       string   // short description
	Category          string   // "optimization" or "installation"
	Subsection        string   // grouping within category (e.g. "Shell", "Dev Tools")
	OS                string   // "all", "linux", "darwin"
	Arch              string   // the only Linux architecture with a build, e.g. "amd64" (empty = every one)
	NeedsSudo         bool     // invoke with sudo bash
	CallsSudo         string   // OS where the script calls sudo itself: "all", "linux" or "" for nowhere
	SudoUnlessFound   []string // Linux: the script calls sudo only to install these commands
	InstalledCmd      string   // command to check if installed (empty = no check)
	InstalledCheck    string   // file path to check if exists (empty = no check)
	InstalledGrepFile string   // "filepath:pattern" — check if file contains pattern
}

// gitTemplateLines stand in shell/gitconfig.template and in no usual ~/.gitconfig.
const gitTemplateLines = "\tmaxRequestBuffer = 200M\n\n[https]\n\tpostBuffer = 524288000\n"

// AllModules returns the full registry, unfiltered.
func AllModules() []Module {
	return []Module{
		// ── Optimizations ──
		{ID: "gnome", Script: "gnome/optimize.sh", Label: "GNOME Optimize", Description: "disable animations, sounds, hot corners, flat mouse, faster repeat, desktop out of swap", Category: "optimization", OS: "linux", InstalledCheck: "$HOME/.config/systemd/user/session.slice.d/10-kickstart-desktop.conf"},
		{ID: "nautilus", Script: "nautilus/optimize.sh", Label: "Nautilus Optimize", Description: "restrict Tracker, limit thumbnails", Category: "optimization", OS: "linux"},
		{ID: "apparmor", Script: "apparmor/setup.sh", Label: "AppArmor Setup", Description: "learning mode with Slack reminder", Category: "optimization", OS: "linux", NeedsSudo: true, InstalledCheck: "/etc/systemd/system/apparmor-enforce.timer"},
		{ID: "apparmor-monitor", Script: "apparmor/monitor.sh", Label: "AppArmor Monitor", Description: "continuous violation alerts via Slack", Category: "optimization", OS: "linux", NeedsSudo: true, InstalledCheck: "/etc/systemd/system/apparmor-monitor.timer"},
		{ID: "usb-monitor", Script: "usb/monitor.sh", Label: "USB Monitor", Description: "alert on new USB device insertions via webhook", Category: "optimization", OS: "linux", NeedsSudo: true, InstalledCheck: "/etc/udev/rules.d/99-usb-monitor.rules"},
		{ID: "kernel-sysctl", Script: "kernel/optimize.sh", Components: []string{"sysctl"}, Label: "Kernel ▸ sysctl.d", Description: "network, memory, conntrack tuning", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledGrepFile: "/etc/sysctl.d/90-kickstart.conf:bbr"},
		{ID: "kernel-ipv6", Script: "kernel/optimize.sh", Components: []string{"ipv6"}, Label: "Kernel ▸ disable IPv6", Description: "turns IPv6 off for the whole machine", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledCheck: "/etc/sysctl.d/91-kickstart-no-ipv6.conf"},
		{ID: "kernel-limits", Script: "kernel/optimize.sh", Components: []string{"limits"}, Label: "Kernel ▸ limits", Description: "file descriptor & process limits", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledGrepFile: "/etc/security/limits.conf:2097152"},
		{ID: "kernel-scheduler", Script: "kernel/optimize.sh", Components: []string{"scheduler"}, Label: "Kernel ▸ I/O scheduler", Description: "none (SSD/NVMe)", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledCheck: "/etc/udev/rules.d/60-scheduler.rules"},
		{ID: "kernel-autotune", Script: "kernel/optimize.sh", Components: []string{"autotune"}, Label: "Kernel ▸ autotune", Description: "RAM-based autotune service", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledCheck: "/etc/systemd/system/autotune.service"},
		{ID: "kernel-cpufreq", Script: "kernel/optimize.sh", Components: []string{"cpufreq"}, Label: "Kernel ▸ CPU governor", Description: "performance pin, pre-boost cap, user RTTIME", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledCheck: "/etc/systemd/system/kickstart-cpu-governor.service"},
		{ID: "sshd", Script: "sshd/setup.sh", Label: "SSH ▸ sshd hardening", Description: "disables password auth", Category: "optimization", OS: "linux", CallsSudo: "linux", InstalledCheck: "/etc/ssh/sshd_config.d/00-kickstart.conf"},

		// ── Installations / Shell ──
		{ID: "shell-zsh", Script: "shell/install.sh", Components: []string{"zsh"}, Label: "zsh + oh-my-zsh", Category: "installation", Subsection: "Shell", OS: "all", CallsSudo: "linux", InstalledCmd: "zsh"},
		{ID: "shell-fzf", Script: "shell/install.sh", Components: []string{"fzf"}, Label: "fzf", Description: "fuzzy finder", Category: "installation", Subsection: "Shell", OS: "all", SudoUnlessFound: []string{"git", "curl"}, InstalledCmd: "fzf"},
		{ID: "shell-starship", Script: "shell/install.sh", Components: []string{"starship"}, Label: "starship prompt", Category: "installation", Subsection: "Shell", OS: "all", CallsSudo: "all", InstalledCmd: "starship"},
		{ID: "shell-direnv", Script: "shell/install.sh", Components: []string{"direnv"}, Label: "direnv", Category: "installation", Subsection: "Shell", OS: "all", CallsSudo: "linux", InstalledCmd: "direnv"},
		{ID: "shell-autosuggestions", Script: "shell/install.sh", Components: []string{"plugins"}, Label: "zsh-autosuggestions", Category: "installation", Subsection: "Shell", OS: "all", SudoUnlessFound: []string{"git", "curl"}, InstalledCheck: "$HOME/.oh-my-zsh/custom/plugins/zsh-autosuggestions"},
		{ID: "shell-syntax-hl", Script: "shell/install.sh", Components: []string{"plugins"}, Label: "zsh-syntax-highlighting", Category: "installation", Subsection: "Shell", OS: "all", SudoUnlessFound: []string{"git", "curl"}, InstalledCheck: "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting"},
		{ID: "shell-nvm", Script: "shell/install.sh", Components: []string{"nvm"}, Label: "nvm", Description: "Node version manager", Category: "installation", Subsection: "Shell", OS: "all", SudoUnlessFound: []string{"git", "curl"}, InstalledCheck: "$HOME/.nvm/nvm.sh"},
		{ID: "shell-fnm", Script: "shell/install.sh", Components: []string{"fnm"}, Label: "fnm", Description: "Fast Node Manager", Category: "installation", Subsection: "Shell", OS: "all", SudoUnlessFound: []string{"curl", "unzip"}, InstalledCmd: "fnm"},
		{ID: "shell-git", Script: "shell/install.sh", Components: []string{"git"}, Label: "git config", Description: "LFS, GitHub over SSH when your key works", Category: "installation", Subsection: "Shell", OS: "all", CallsSudo: "linux", InstalledGrepFile: "$HOME/.gitconfig:" + gitTemplateLines},
		{ID: "shell-byobu", Script: "shell/install.sh", Components: []string{"byobu"}, Label: "byobu + tmux", Category: "installation", Subsection: "Shell", OS: "linux", CallsSudo: "linux", InstalledCmd: "byobu"},

		// ── Installations / Terminal ──
		{ID: "terminal-ncdu", Script: "terminal/install.sh", Components: []string{"ncdu"}, Label: "ncdu", Description: "disk analyzer", Category: "installation", Subsection: "Terminal", OS: "all", CallsSudo: "linux", InstalledCmd: "ncdu"},
		{ID: "yazi", Script: "yazi/install.sh", Label: "Yazi", Description: "terminal file manager", Category: "installation", Subsection: "Terminal", OS: "all", CallsSudo: "all", InstalledCmd: "yazi"},

		// ── Installations / Dev Tools ──
		{ID: "docker", Script: "docker/install.sh", Label: "Docker", Description: "engine, compose, buildx, daemon config", Category: "installation", Subsection: "Dev Tools", OS: "all", CallsSudo: "all", InstalledCmd: "docker"},
		{ID: "go", Script: "go/install.sh", Label: "Go", Description: "programming language from go.dev", Category: "installation", Subsection: "Dev Tools", OS: "all", CallsSudo: "all", InstalledCmd: "go"},
		{ID: "neovim", Script: "neovim/install.sh", Label: "Neovim + LazyVim", Description: "editor with IDE features", Category: "installation", Subsection: "Dev Tools", OS: "all", CallsSudo: "linux", InstalledCmd: "nvim"},

		// ── Installations / Browsers & Apps ──
		{ID: "browser-chrome", Script: "browsers/install.sh", Components: []string{"chrome"}, Label: "Google Chrome", Category: "installation", Subsection: "Browsers & Apps", OS: "linux", CallsSudo: "linux", InstalledCmd: "google-chrome"},
		{ID: "browser-brave", Script: "browsers/install.sh", Components: []string{"brave"}, Label: "Brave", Category: "installation", Subsection: "Browsers & Apps", OS: "linux", CallsSudo: "linux", InstalledCmd: "brave-browser"},
		{ID: "app-signal", Script: "browsers/install.sh", Components: []string{"signal"}, Label: "Signal Desktop", Category: "installation", Subsection: "Browsers & Apps", OS: "linux", Arch: "amd64", CallsSudo: "linux", InstalledCmd: "signal-desktop"},
		{ID: "peazip", Script: "peazip/install.sh", Label: "PeaZip", Description: "archive manager (200+ formats)", Category: "installation", Subsection: "Browsers & Apps", OS: "linux", Arch: "amd64", CallsSudo: "linux", InstalledCmd: "peazip"},
	}
}

// ForOS returns modules matching the given OS ("linux" or "darwin").
func ForOS(goos string) []Module {
	all := AllModules()
	filtered := make([]Module, 0, len(all))
	for _, m := range all {
		if m.OS == "all" || m.OS == goos {
			filtered = append(filtered, m)
		}
	}
	return filtered
}

// ForMachine returns modules that can be installed on the given OS and architecture.
func ForMachine(goos, goarch string) []Module {
	all := ForOS(goos)
	filtered := make([]Module, 0, len(all))
	for _, m := range all {
		if goos != "linux" || m.Arch == "" || m.Arch == goarch {
			filtered = append(filtered, m)
		}
	}
	return filtered
}

// AsksSudo reports whether running the module leads to a call of sudo. found tells
// whether a command is on this machine.
func (m Module) AsksSudo(goos string, uninstall bool, found func(string) bool) bool {
	if m.NeedsSudo || m.CallsSudo == "all" || m.CallsSudo == "linux" && goos == "linux" {
		return true
	}
	if uninstall {
		return false
	}
	if goos == "darwin" {
		// The scripts install a missing Homebrew first, and its installer calls sudo.
		return (m.CallsSudo != "" || len(m.SudoUnlessFound) > 0) && !found("brew")
	}
	for _, cmd := range m.SudoUnlessFound {
		if !found(cmd) {
			return true
		}
	}
	return false
}

// NeedsUserInfo returns true if any module in the selection requires the GitInfo screen.
func NeedsUserInfo(selected []Module) bool {
	for _, m := range selected {
		if m.ID == "shell-git" {
			return true
		}
	}
	return false
}

// NeedsWebhook returns true if apparmor or usb-monitor is in the selection.
func NeedsWebhook(selected []Module) bool {
	for _, m := range selected {
		if m.ID == "apparmor" || m.ID == "apparmor-monitor" || m.ID == "usb-monitor" {
			return true
		}
	}
	return false
}

// InstallSubsections returns the ordered list of subsection names for installations.
func InstallSubsections() []string {
	return []string{"Shell", "Terminal", "Dev Tools", "Browsers & Apps"}
}

// ScriptGroup represents a single script invocation with merged components.
type ScriptGroup struct {
	Script     string
	Components []string
	Label      string
	NeedsSudo  bool
	ModuleIDs  []string
	Labels     []string // menu names of the merged modules
}

// GroupByScript merges selected modules that share the same script path.
func GroupByScript(selected []Module) []ScriptGroup {
	seen := map[string]int{}
	var groups []ScriptGroup

	for _, m := range selected {
		key := m.Script
		if idx, ok := seen[key]; ok && len(m.Components) > 0 {
			groups[idx].Components = append(groups[idx].Components, m.Components...)
			groups[idx].ModuleIDs = append(groups[idx].ModuleIDs, m.ID)
			groups[idx].Labels = append(groups[idx].Labels, m.Label)
		} else {
			seen[key] = len(groups)
			groups = append(groups, ScriptGroup{
				Script:     m.Script,
				Components: append([]string{}, m.Components...),
				Label:      m.Label,
				NeedsSudo:  m.NeedsSudo,
				ModuleIDs:  []string{m.ID},
				Labels:     []string{m.Label},
			})
		}
	}
	return groups
}
