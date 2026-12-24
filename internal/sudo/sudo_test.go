package sudo

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// fakeSudo puts a sudo in front of the real one. Inside it, $D is a folder for its state.
func fakeSudo(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "sudo"), []byte("#!/bin/bash\nD="+dir+"\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
}

func TestPrompt(t *testing.T) {
	for name, tc := range map[string]struct {
		body string
		want error
	}{
		"accepted":       {`[ "$1" = -v ] && touch "$D/ok"; [ -e "$D/ok" ]`, nil},
		"refused":        {`exit 1`, ErrRefused},
		"asks each time": {`[ "$1" = -v ]`, ErrAlwaysAsks},
	} {
		t.Run(name, func(t *testing.T) {
			fakeSudo(t, tc.body)
			if Ready() {
				t.Error("Ready before the password was given")
			}
			var out bytes.Buffer
			p := &Prompt{}
			p.SetStdout(&out)
			if err := p.Run(); !errors.Is(err, tc.want) {
				t.Errorf("Run = %v, want %v", err, tc.want)
			}
			if out.Len() == 0 {
				t.Error("the user is not told why sudo asks")
			}
			if Ready() != (tc.want == nil) {
				t.Errorf("Ready = %v afterwards", Ready())
			}
		})
	}
}

func TestPrompt_NoSudo(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	if err := (&Prompt{}).Run(); !errors.Is(err, ErrMissing) {
		t.Errorf("Run = %v, want %v", err, ErrMissing)
	}
}
