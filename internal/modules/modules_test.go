package modules_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"
	"testing/fstest"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

// load reads the definitions that are shipped.
func load(t *testing.T) []modules.Module {
	t.Helper()
	mods, err := modules.Load(os.DirFS(repoRoot(t)))
	if err != nil {
		t.Fatal(err)
	}
	return mods
}

func byID(t *testing.T, id string) modules.Module {
	t.Helper()
	for _, m := range load(t) {
		if m.ID == id {
			return m
		}
	}
	t.Fatalf("no module %q", id)
	return modules.Module{}
}

// The ids are on people's command lines, in their profiles and in the names of the records, and
// the rest decides what an item does. v1.12.0.json is the registry of that version.
func TestLoad_KeepsTheItemsOfV1120(t *testing.T) {
	t.Parallel()
	var old []struct {
		ID, Script, OS, Arch, CallsSudo                 string
		Components, SudoUnlessFound                     []string
		NeedsSudo                                       bool
		InstalledCmd, InstalledCheck, InstalledGrepFile string
	}
	data, err := os.ReadFile("testdata/v1.12.0.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &old); err != nil {
		t.Fatal(err)
	}
	if len(old) != 31 {
		t.Fatalf("%d items in the test data", len(old))
	}
	now := load(t)
	last := -1
	for _, o := range old {
		at := slices.IndexFunc(now, func(m modules.Module) bool { return m.ID == o.ID })
		if at < 0 {
			t.Errorf("%s is gone", o.ID)
			continue
		}
		if at < last {
			t.Errorf("%s moved up", o.ID)
		}
		last = at
		m := now[at]
		var components []string
		if m.Component != "" {
			components = []string{m.Component}
		}
		grep := ""
		if m.Installed.Grep != nil {
			grep = m.Installed.Grep.File + ":" + m.Installed.Grep.Text
		}
		for field, v := range map[string][2]any{
			"script":          {m.Script, o.Script},
			"component":       {components, o.Components},
			"os":              {m.OS, o.OS},
			"arch":            {m.Arch, o.Arch},
			"root":            {m.Root, o.NeedsSudo},
			"sudo":            {m.Sudo, o.CallsSudo},
			"sudoUnlessFound": {m.SudoUnlessFound, o.SudoUnlessFound},
			"installed.cmd":   {m.Installed.Cmd, o.InstalledCmd},
			"installed.file":  {m.Installed.File, o.InstalledCheck},
			"installed.grep":  {grep, o.InstalledGrepFile},
		} {
			if !reflect.DeepEqual(v[0], v[1]) {
				t.Errorf("%s: %s is %v, was %v", o.ID, field, v[0], v[1])
			}
		}
	}
}

// One JSON object and its script are all that a new item needs, so nothing else would notice a
// typing mistake in one or a script without the other.
func TestDefinitions_MatchTheScripts(t *testing.T) {
	t.Parallel()
	parts := regexp.MustCompile(`(?m)^ALL_COMPONENTS=\(([^)]*)\)`)
	takesArguments := regexp.MustCompile(`(?m)^[^#\n]*(parse_update_flag "\$@"|--uninstall\))`)
	defined := map[string][]string{}
	for _, m := range load(t) {
		defined[m.Script] = append(defined[m.Script], m.Component)
	}

	scripts, err := filepath.Glob(filepath.Join(repoRoot(t), "modules", "*", "*.sh"))
	if err != nil {
		t.Fatal(err)
	}
	for _, file := range scripts {
		name := filepath.Base(filepath.Dir(file)) + "/" + filepath.Base(file)
		body := readRepoFile(t, "modules", name)
		if !takesArguments.MatchString(body) {
			if defined[name] != nil {
				t.Errorf("%s has a definition but takes no --update and --uninstall", name)
			}
			continue // a file that a module installs or includes
		}
		want := []string{""}
		if found := parts.FindStringSubmatch(body); found != nil {
			want = strings.Fields(found[1])
		}
		for _, c := range want {
			if !slices.Contains(defined[name], c) {
				t.Errorf("%s: no definition for component %q", name, c)
			}
		}
		for _, c := range defined[name] {
			if !slices.Contains(want, c) {
				t.Errorf("%s has no component %q", name, c)
			}
		}
	}
}

const goodItem = `{"id": "a", "order": 1, "script": "x/run.sh", "label": "A", "readme": "A.", "category": "optimization", "os": "all"}`

func TestLoad_RefusesMistakes(t *testing.T) {
	t.Parallel()
	replace := func(old, new string) string { return "[" + strings.Replace(goodItem, old, new, 1) + "]" }
	add := func(field string) string { return replace(`"id"`, field+`, "id"`) }
	for name, tc := range map[string]struct{ json, want string }{
		"nothing wrong":      {"[" + goodItem + "]", ""},
		"unknown key":        {add(`"lable": "x"`), "lable"},
		"not a list":         {goodItem, "cannot unmarshal"},
		"text after it":      {"[" + goodItem + "] x", "after"},
		"no items":           {"[]", "defines an item"},
		"same id":            {"[" + goodItem + "," + strings.Replace(goodItem, `"order": 1`, `"order": 2`, 1) + "]", "two items"},
		"same order":         {"[" + goodItem + "," + strings.Replace(goodItem, `"a"`, `"b"`, 1) + "]", "same order"},
		"id with a path":     {replace(`"a"`, `"../a"`), "id must be"},
		"id like a flag":     {replace(`"a"`, `"-a"`), "id must be"},
		"no readme":          {replace(`"A."`, `""`), "required"},
		"script elsewhere":   {replace("x/run.sh", "y/run.sh"), "not next to"},
		"no script":          {replace("run.sh", "gone.sh"), "gone.sh"},
		"unknown category":   {replace("optimization", "tool"), "category"},
		"no subsection":      {replace("optimization", "installation"), "subsection"},
		"unknown os":         {replace(`"all"`, `"macos"`), "unknown os"},
		"unknown sudo":       {add(`"sudo": "yes"`), "unknown sudo"},
		"unknown input":      {add(`"inputs": ["name"]`), "unknown input"},
		"two traces":         {add(`"installed": {"cmd": "a", "file": "/a"}`), "one of"},
		"pattern, no group":  {add(`"update": {"command": ["a"], "pattern": "x", "source": "go.dev"}`), "group"},
		"bad pattern":        {add(`"update": {"command": ["a"], "pattern": "(", "source": "go.dev"}`), "missing closing"},
		"unknown source":     {add(`"update": {"command": ["a"], "pattern": "(x)", "source": "gitlab:a/b"}`), "source"},
		"source, no project": {add(`"update": {"command": ["a"], "pattern": "(x)", "source": "github:a"}`), "source"},
	} {
		_, err := modules.Load(fstest.MapFS{
			"modules/x/module.json": {Data: []byte(tc.json)},
			"modules/x/run.sh":      {},
			"modules/y/run.sh":      {},
		})
		if (err == nil) != (tc.want == "") || err != nil && !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: got %v, want %q", name, err, tc.want)
		}
	}
}

// A script that runs as root as a whole can do anything, so a new one is a decision.
func TestRoot_AllowedScriptsOnly(t *testing.T) {
	t.Parallel()
	for _, m := range load(t) {
		if m.Root && !slices.Contains([]string{"apparmor/setup.sh", "apparmor/monitor.sh", "usb/monitor.sh"}, m.Script) {
			t.Errorf("%s runs %s as root", m.ID, m.Script)
		}
	}
}

func TestInputs(t *testing.T) {
	t.Parallel()
	asks := func(input string) []string {
		var ids []string
		for _, m := range load(t) {
			if modules.AnyNeeds([]modules.Module{m}, input) {
				ids = append(ids, m.ID)
			}
		}
		return ids
	}
	if got := asks(modules.InputGitIdentity); !slices.Equal(got, []string{"shell-git"}) {
		t.Errorf("a name and an e-mail for %v", got)
	}
	if got := asks(modules.InputWebhook); !slices.Equal(got, []string{"apparmor", "apparmor-monitor", "usb-monitor"}) {
		t.Errorf("a webhook for %v", got)
	}
}

func TestSubsections(t *testing.T) {
	t.Parallel()
	if got := modules.Subsections(load(t)); !slices.Equal(got, []string{"Shell", "Terminal", "Dev Tools", "Browsers & Apps"}) {
		t.Errorf("got %q", got)
	}
}

// "[installed]" has to mean that the module was applied, so its trace must come from the module's own script.
func TestInstalledTrace_ComesFromTheScript(t *testing.T) {
	t.Parallel()
	for id, file := range map[string]string{
		"gnome":     "gnome/optimize.sh",
		"apparmor":  "apparmor/setup.sh",
		"shell-git": "shell/gitconfig.template",
	} {
		in := byID(t, id).Installed
		trace := strings.TrimPrefix(in.File, "$HOME")
		if in.Grep != nil {
			trace = in.Grep.Text
		}
		if trace == "" || !strings.Contains(readRepoFile(t, "modules", file), trace) {
			t.Errorf("%s: %q is not in modules/%s", id, trace, file)
		}
	}
	// Nautilus only changes settings, which leaves no file of its own.
	if m := byID(t, "nautilus"); m.Installed != (modules.Installed{}) {
		t.Errorf("nautilus claims a trace: %+v", m.Installed)
	}
}

func TestForMachine(t *testing.T) {
	t.Parallel()
	all := load(t)
	has := func(goos, goarch, id string) bool {
		return slices.ContainsFunc(modules.ForMachine(all, goos, goarch), func(m modules.Module) bool { return m.ID == id })
	}
	for _, id := range []string{"app-signal", "peazip"} {
		if !has("linux", "amd64", id) || has("linux", "arm64", id) || has("darwin", "amd64", id) {
			t.Errorf("%s has a build only for Linux on amd64", id)
		}
	}
	for _, id := range []string{"browser-chrome", "browser-brave", "docker"} {
		if !has("linux", "arm64", id) {
			t.Errorf("arm64 lost %s, which has a build", id)
		}
	}
	if has("darwin", "arm64", "gnome") || !has("darwin", "arm64", "docker") {
		t.Error("macOS gets the items for all systems and none of Linux")
	}
	if !(modules.Module{OS: "all", Arch: "amd64"}).RunsOn("darwin", "arm64") {
		t.Error("the Linux builds must not decide what macOS offers")
	}
}

// A script that calls sudo and is not marked would wait for a password nobody can type.
func TestAsksSudo_CoversTheScripts(t *testing.T) {
	t.Parallel()
	none := func(string) bool { return false }
	callsSudo := regexp.MustCompile(`(?m)^[^#\n]*\bsudo `)
	for _, m := range load(t) {
		if m.Component == "" && callsSudo.MatchString(readRepoFile(t, "modules", m.Script)) && !m.AsksSudo("linux", false, none) {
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
