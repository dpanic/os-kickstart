package main

import (
	"embed"
	"fmt"
	"os"
	"runtime"
	"runtime/debug"
	"strings"

	"github.com/dpanic/os-kickstart/v2/internal/cli"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/record"
	"github.com/dpanic/os-kickstart/v2/internal/tui"
	"golang.org/x/term"
)

//go:generate go run ./internal/readme

//go:embed all:modules
var assets embed.FS

var (
	version = "dev"
	commit  = "none"
)

func main() {
	info, _ := debug.ReadBuildInfo()
	version = versionOf(version, info)
	all, err := modules.Load(assets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(1)
	}
	state, err := record.Default()
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(1)
	}
	cfg := engine.Config{Assets: assets, Version: version, State: state}
	if len(os.Args) == 1 {
		os.Exit(tui.Run(tui.Config{Engine: cfg, Modules: modules.ForMachine(all, runtime.GOOS, runtime.GOARCH)}, os.Stdout))
	}
	os.Exit(cli.Run(cli.Config{
		Engine:   cfg,
		Modules:  all,
		Commit:   commit,
		OS:       runtime.GOOS,
		Arch:     runtime.GOARCH,
		In:       os.Stdin,
		Out:      os.Stdout,
		Err:      os.Stderr,
		Terminal: term.IsTerminal(int(os.Stdin.Fd())) && term.IsTerminal(int(os.Stdout.Fd())),
	}, os.Args[1:]))
}

// versionOf is the version a release was built with, or the one `go install` recorded.
func versionOf(built string, info *debug.BuildInfo) string {
	if built != "dev" || info == nil || info.Main.Version == "" || info.Main.Version == "(devel)" {
		return built
	}
	return strings.TrimPrefix(info.Main.Version, "v")
}
