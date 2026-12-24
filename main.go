package main

import (
	"embed"
	"fmt"
	"os"
	"runtime/debug"
	"strings"

	"github.com/dpanic/os-kickstart/internal/tui"
)

//go:embed all:modules
var assets embed.FS

var (
	version = "dev"
	commit  = "none"
)

func main() {
	info, _ := debug.ReadBuildInfo()
	version = versionOf(version, info)
	if len(os.Args) == 2 && os.Args[1] == "--version" {
		fmt.Printf("kickstart %s (%s)\n", version, commit)
		return
	}
	os.Exit(tui.Run(tui.Config{
		Assets:  assets,
		Version: version,
		Commit:  commit,
	}, os.Stdout))
}

// versionOf is the version a release was built with, or the one `go install` recorded.
func versionOf(built string, info *debug.BuildInfo) string {
	if built != "dev" || info == nil || info.Main.Version == "" || info.Main.Version == "(devel)" {
		return built
	}
	return strings.TrimPrefix(info.Main.Version, "v")
}
