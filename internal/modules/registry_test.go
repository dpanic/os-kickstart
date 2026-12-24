package modules_test

import (
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/dpanic/os-kickstart/internal/modules"
)

func TestAllModules_ReturnsNonEmpty(t *testing.T) {
	t.Parallel()
	mods := modules.AllModules()
	if len(mods) == 0 {
		t.Fatal("expected non-empty module list")
	}
}

func TestAllModules_HasOptimizationsAndInstallations(t *testing.T) {
	t.Parallel()
	mods := modules.AllModules()
	hasOpt := false
	hasInst := false
	for _, m := range mods {
		if m.Category == "optimization" {
			hasOpt = true
		}
		if m.Category == "installation" {
			hasInst = true
		}
	}
	if !hasOpt {
		t.Error("expected at least one optimization module")
	}
	if !hasInst {
		t.Error("expected at least one installation module")
	}
}

func TestForOS_FiltersLinuxOnlyOnDarwin(t *testing.T) {
	t.Parallel()
	mods := modules.ForOS("darwin")
	for _, m := range mods {
		if m.OS == "linux" {
			t.Errorf("linux-only module %q should not appear on darwin", m.ID)
		}
	}
}

func TestForOS_IncludesAllAndLinuxOnLinux(t *testing.T) {
	t.Parallel()
	mods := modules.ForOS("linux")
	hasLinux := false
	hasAll := false
	for _, m := range mods {
		if m.OS == "linux" {
			hasLinux = true
		}
		if m.OS == "all" {
			hasAll = true
		}
	}
	if !hasLinux {
		t.Error("expected linux-specific modules on linux")
	}
	if !hasAll {
		t.Error("expected cross-platform modules on linux")
	}
}

func TestKernelCpufreq_LinuxNoSudo(t *testing.T) {
	t.Parallel()
	var found modules.Module
	ok := false
	for _, m := range modules.AllModules() {
		if m.ID == "kernel-cpufreq" {
			found = m
			ok = true
			break
		}
	}
	if !ok {
		t.Fatal("expected kernel-cpufreq module")
	}
	if found.OS != "linux" {
		t.Errorf("OS = %q, want linux", found.OS)
	}
	if found.NeedsSudo {
		t.Error("NeedsSudo should be false; the script calls sudo itself")
	}
	if found.Script != "kernel/optimize.sh" {
		t.Errorf("Script = %q, want kernel/optimize.sh", found.Script)
	}
	if len(found.Components) != 1 || found.Components[0] != "cpufreq" {
		t.Errorf("Components = %v, want [cpufreq]", found.Components)
	}
	if found.InstalledCheck != "/etc/systemd/system/kickstart-cpu-governor.service" {
		t.Errorf("InstalledCheck = %q", found.InstalledCheck)
	}
}

func TestNeedsSudo_AllowedModulesOnly(t *testing.T) {
	t.Parallel()
	mods := modules.AllModules()
	allowed := map[string]bool{
		"apparmor/setup.sh":   true,
		"apparmor/monitor.sh": true,
		"usb/monitor.sh":      true,
	}
	for _, m := range mods {
		if m.NeedsSudo && !allowed[m.Script] {
			t.Errorf("module %q has NeedsSudo but is not in the allowed list", m.ID)
		}
	}
}

func TestGroupByScript_MergesComponents(t *testing.T) {
	t.Parallel()
	selected := []modules.Module{
		{ID: "shell-zsh", Script: "shell/install.sh", Components: []string{"zsh"}},
		{ID: "shell-fzf", Script: "shell/install.sh", Components: []string{"fzf"}},
		{ID: "docker", Script: "docker/install.sh"},
	}
	groups := modules.GroupByScript(selected)
	if len(groups) != 2 {
		t.Fatalf("expected 2 groups, got %d", len(groups))
	}
	if len(groups[0].Components) != 2 {
		t.Errorf("expected 2 components for shell, got %d", len(groups[0].Components))
	}
	if groups[0].Components[0] != "zsh" || groups[0].Components[1] != "fzf" {
		t.Errorf("wrong components: %v", groups[0].Components)
	}
	if len(groups[1].Components) != 0 {
		t.Errorf("docker should have no components, got %v", groups[1].Components)
	}
}

func TestNeedsUserInfo_OnlyGit(t *testing.T) {
	t.Parallel()
	if modules.NeedsUserInfo([]modules.Module{{ID: "docker"}}) {
		t.Error("docker should not need user info")
	}
	if !modules.NeedsUserInfo([]modules.Module{{ID: "shell-git"}}) {
		t.Error("shell-git should need user info")
	}
	if modules.NeedsUserInfo([]modules.Module{{ID: "apparmor"}, {ID: "apparmor-monitor"}}) {
		t.Error("the AppArmor scripts never read a name or an e-mail")
	}
}

func TestNeedsWebhook_ApparmorModules(t *testing.T) {
	t.Parallel()
	if modules.NeedsWebhook([]modules.Module{{ID: "docker"}}) {
		t.Error("docker should not need webhook")
	}
	if !modules.NeedsWebhook([]modules.Module{{ID: "apparmor"}}) {
		t.Error("apparmor should need webhook")
	}
	if !modules.NeedsWebhook([]modules.Module{{ID: "apparmor-monitor"}}) {
		t.Error("apparmor-monitor should need webhook")
	}
}

func byID(t *testing.T, id string) modules.Module {
	t.Helper()
	for _, m := range modules.AllModules() {
		if m.ID == id {
			return m
		}
	}
	t.Fatalf("no module %q", id)
	return modules.Module{}
}

// "[installed]" has to mean that the module was applied, so its trace must come from the module's own script.
func TestInstalledTrace_ComesFromTheScript(t *testing.T) {
	t.Parallel()
	for id, file := range map[string]string{
		"gnome":     "gnome/optimize.sh",
		"apparmor":  "apparmor/setup.sh",
		"shell-git": "shell/gitconfig.template",
	} {
		m := byID(t, id)
		if m.InstalledCmd != "" {
			t.Errorf("%s: a command on the machine says nothing about the module", id)
		}
		trace := strings.TrimPrefix(m.InstalledCheck, "$HOME")
		if trace == "" {
			_, trace, _ = strings.Cut(m.InstalledGrepFile, ":")
		}
		if trace == "" || !strings.Contains(readRepoFile(t, "modules", file), trace) {
			t.Errorf("%s: %q is not in modules/%s", id, trace, file)
		}
	}
	if got := byID(t, "sshd").InstalledCheck; got != "/etc/ssh/sshd_config.d/00-kickstart.conf" {
		t.Errorf("sshd: InstalledCheck = %q", got)
	}
	// Nautilus only changes settings, which leaves no file of its own.
	if m := byID(t, "nautilus"); m.InstalledCmd+m.InstalledCheck+m.InstalledGrepFile != "" {
		t.Errorf("nautilus claims a trace: %+v", m)
	}
}

func TestKernelIPv6(t *testing.T) {
	t.Parallel()
	m := byID(t, "kernel-ipv6")
	if m.OS != "linux" || m.Script != "kernel/optimize.sh" || !slices.Equal(m.Components, []string{"ipv6"}) {
		t.Errorf("wrong entry: %+v", m)
	}
	if m.Label != "Kernel ▸ disable IPv6" || !strings.Contains(m.Description, "turns IPv6 off for the whole machine") {
		t.Errorf("the menu does not say what it does: %q, %q", m.Label, m.Description)
	}
	if m.InstalledCheck != "/etc/sysctl.d/91-kickstart-no-ipv6.conf" {
		t.Errorf("InstalledCheck = %q", m.InstalledCheck)
	}
}

func TestForMachine_HidesModulesWithoutABuild(t *testing.T) {
	t.Parallel()
	has := func(mods []modules.Module, id string) bool {
		return slices.ContainsFunc(mods, func(m modules.Module) bool { return m.ID == id })
	}
	amd, arm := modules.ForMachine("linux", "amd64"), modules.ForMachine("linux", "arm64")
	for _, id := range []string{"app-signal", "peazip"} {
		if !has(amd, id) || has(arm, id) {
			t.Errorf("%s: on amd64 %v, on arm64 %v; want only amd64", id, has(amd, id), has(arm, id))
		}
	}
	if !has(arm, "browser-chrome") || !has(arm, "browser-brave") || !has(arm, "docker") {
		t.Error("arm64 lost a module that has a build")
	}
	if len(modules.ForMachine("darwin", "arm64")) != len(modules.ForOS("darwin")) {
		t.Error("the Linux builds must not decide what macOS offers")
	}
}

// A script that calls sudo and is not marked would wait for a password nobody can type.
func TestAsksSudo_CoversTheScripts(t *testing.T) {
	t.Parallel()
	none := func(string) bool { return false }
	callsSudo := regexp.MustCompile(`(?m)^[^#\n]*\bsudo `)
	for _, m := range modules.AllModules() {
		if len(m.Components) == 0 && callsSudo.MatchString(readRepoFile(t, "modules", m.Script)) && !m.AsksSudo("linux", false, none) {
			t.Errorf("%s: %s calls sudo", m.ID, m.Script)
		}
	}
}

func TestAsksSudo(t *testing.T) {
	t.Parallel()
	all := func(string) bool { return true }
	none := func(string) bool { return false }
	for _, tc := range []struct {
		id, goos  string
		uninstall bool
		found     func(string) bool
		want      bool
	}{
		{"gnome", "linux", false, none, false},
		{"apparmor", "linux", true, all, true},
		{"kernel-sysctl", "linux", false, all, true},
		{"sshd", "linux", true, all, true},
		{"shell-zsh", "linux", false, all, true},
		{"shell-zsh", "darwin", false, all, false},
		{"shell-fzf", "linux", false, none, true},
		{"shell-fzf", "linux", false, all, false},
		{"shell-fzf", "linux", true, none, false},
		{"terminal-ncdu", "darwin", false, all, false},
		{"terminal-ncdu", "darwin", false, none, true},
		{"go", "darwin", false, all, true},
	} {
		if got := byID(t, tc.id).AsksSudo(tc.goos, tc.uninstall, tc.found); got != tc.want {
			t.Errorf("%s on %s, uninstall %v: got %v, want %v", tc.id, tc.goos, tc.uninstall, got, tc.want)
		}
	}
}
