package record

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

func TestDefault(t *testing.T) {
	t.Setenv("HOME", "/home/x")
	for xdg, want := range map[string]string{
		"/state":   "/state/kickstart",
		"":         "/home/x/.local/state/kickstart",
		"relative": "/home/x/.local/state/kickstart",
	} {
		t.Setenv("XDG_STATE_HOME", xdg)
		got, err := Default()
		if err != nil || got.User != want || got.Root != "/var/lib/kickstart" {
			t.Errorf("XDG_STATE_HOME=%q: %+v, %v", xdg, got, err)
		}
	}
}

func TestChanges(t *testing.T) {
	t.Parallel()
	s := State{User: t.TempDir(), Root: t.TempDir()}
	write := func(dir, id, text string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(dir, "items"), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "items", id), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write(s.User, "a", "package\tapt\tncdu\nline\t/etc/x\tred \x1b[31m\n\n")
	write(s.Root, "b", "unit\tx.timer\n")
	for _, tc := range []struct {
		m    modules.Module
		want []string
	}{
		{modules.Module{ID: "a"}, []string{"package apt ncdu", "line /etc/x red  [31m"}},
		{modules.Module{ID: "b", Root: true}, []string{"unit x.timer"}},
		{modules.Module{ID: "b"}, nil},
	} {
		if got, err := s.Changes(tc.m); err != nil || !slices.Equal(got, tc.want) {
			t.Errorf("%+v: %q, %v", tc.m, got, err)
		}
	}
	if err := os.Mkdir(filepath.Join(s.User, "items", "c"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Changes(modules.Module{ID: "c"}); err == nil {
		t.Error("a record that cannot be read looks like no record")
	}
}

func TestHistory(t *testing.T) {
	t.Parallel()
	s := State{User: filepath.Join(t.TempDir(), "kickstart")}
	if last, err := s.Last(); err != nil || len(last) != 0 {
		t.Errorf("no history yet: %v, %v", last, err)
	}
	for _, e := range []Entry{{ID: "a", Action: "install"}, {ID: "b", Exit: 1}} {
		if err := s.Append(e); err != nil {
			t.Fatal(err)
		}
	}
	f, err := os.OpenFile(s.historyFile(), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString("{\"id\":\"b\",\"ex\n"); err != nil {
		t.Fatal(err)
	}
	f.Close()
	if err := s.Append(Entry{ID: "a", Action: "uninstall"}); err != nil {
		t.Fatal(err)
	}
	last, err := s.Last()
	if err != nil || len(last) != 2 || last["a"].Action != "uninstall" || last["b"].Exit != 1 {
		t.Errorf("%+v, %v", last, err)
	}
	for path, want := range map[string]os.FileMode{s.User: 0o700, s.historyFile(): 0o600} {
		if fi, err := os.Stat(path); err != nil || fi.Mode().Perm() != want {
			t.Errorf("%s: %v, %v, want %v", path, fi, err, want)
		}
	}
}
