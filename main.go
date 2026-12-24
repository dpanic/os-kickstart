package main

import (
	"embed"
	"os"

	"github.com/dpanic/os-kickstart/internal/tui"
)

//go:embed all:modules
var assets embed.FS

var (
	version = "dev"
	commit  = "none"
)

func main() {
	os.Exit(tui.Run(tui.Config{
		Assets:  assets,
		Version: version,
		Commit:  commit,
	}, os.Stdout))
}
