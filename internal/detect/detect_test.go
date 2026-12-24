package detect

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

func TestGetLatestGoVersion(t *testing.T) {
	t.Parallel()
	if strings.Contains(goReleasesURL, "include=all") {
		t.Error("the list of all versions starts with release candidates")
	}
	files := strings.Repeat(`{"filename":"go.tar.gz","version":"go9.9.9"},`, 100)
	for name, tc := range map[string]struct{ body, want string }{
		"two stable":        {`[{"version":"go1.27.5","stable":true,"files":[` + strings.TrimSuffix(files, ",") + `]},{"version":"go1.26.12","stable":true}]`, "1.27.5"},
		"candidate first":   {`[{"version":"go1.28rc1","stable":false},{"version":"go1.27.5","stable":true}]`, "1.27.5"},
		"nothing":           {`[]`, ""},
		"not a list at all": {`<html>`, ""},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(tc.body))
		}))
		if got := getLatestGoVersion(t.Context(), srv.URL); got != tc.want {
			t.Errorf("%s: %q, want %q", name, got, tc.want)
		}
		srv.Close()
	}
}

func TestNewer(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		a, b string
		want bool
	}{
		{"1.27.5", "1.27.4", true},
		{"1.27.10", "1.27.9", true},
		{"1.27.5", "1.27.5", false},
		{"1.27.4", "1.27.5", false},
		{"1.26.12", "1.27.0", false},
		{"", "1.27.5", false},
	} {
		if got := newer(tc.a, tc.b); got != tc.want {
			t.Errorf("newer(%q, %q) = %v", tc.a, tc.b, got)
		}
	}
}

func TestApplied(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	template, err := os.ReadFile("../../modules/shell/gitconfig.template")
	if err != nil {
		t.Fatal(err)
	}
	all, err := modules.Load(os.DirFS("../.."))
	if err != nil {
		t.Fatal(err)
	}
	git := all[slices.IndexFunc(all, func(m modules.Module) bool { return m.ID == "shell-git" })]
	for name, tc := range map[string]struct {
		config string
		want   bool
	}{
		"the user's own": {"[user]\n\tname = A\n[http]\n\tpostBuffer = 1048576000\n", false},
		"the template":   {string(template), true},
	} {
		if err := os.WriteFile(filepath.Join(home, ".gitconfig"), []byte(tc.config), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := Applied(git); got != tc.want {
			t.Errorf("%s: applied = %v, want %v", name, got, tc.want)
		}
	}
}

func TestAll(t *testing.T) {
	// Nothing else is on PATH, so that no real program answers.
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	if err := os.WriteFile(filepath.Join(dir, "tool"), []byte("#!/bin/sh\necho tool 1.2.3"), 0o755); err != nil {
		t.Fatal(err)
	}
	got := All(t.Context(), []modules.Module{
		{Installed: modules.Installed{Cmd: "tool"}},
		{Installed: modules.Installed{Cmd: "gone"}},
		{Installed: modules.Installed{File: filepath.Join(dir, "tool")}},
		{},
		{Installed: modules.Installed{Cmd: "tool"}, Update: &modules.Update{Command: []string{"gone"}, Pattern: `(\d+)`, Source: modules.SourceGo}},
	})
	want := []State{{Installed: true, Version: "1.2.3"}, {}, {Installed: true}, {}, {Installed: true}}
	if !slices.Equal(got, want) {
		t.Errorf("got %+v, want %+v", got, want)
	}
}
