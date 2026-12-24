package main

import (
	"io/fs"
	"runtime/debug"
	"strings"
	"testing"
)

// Everything under modules/ is packed into the binary and unpacked on the user's machine.
func TestOnlyModulesAreEmbedded(t *testing.T) {
	err := fs.WalkDir(assets, "modules", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := d.Name()
		if strings.HasSuffix(name, "-test.sh") || strings.HasSuffix(name, "~") || strings.HasSuffix(name, ".pyc") || name == "__pycache__" {
			t.Errorf("%s does not belong in the program", path)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestVersionOf(t *testing.T) {
	installed := &debug.BuildInfo{Main: debug.Module{Version: "v1.12.0"}}
	for _, tt := range []struct {
		name, built, want string
		info              *debug.BuildInfo
	}{
		{"release", "1.12.0", "1.12.0", &debug.BuildInfo{Main: debug.Module{Version: "v9.9.9"}}},
		{"go install", "dev", "1.12.0", installed},
		{"go build", "dev", "dev", &debug.BuildInfo{Main: debug.Module{Version: "(devel)"}}},
		{"no information", "dev", "dev", nil},
	} {
		if got := versionOf(tt.built, tt.info); got != tt.want {
			t.Errorf("%s: got %q, want %q", tt.name, got, tt.want)
		}
	}
}
