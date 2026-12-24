// Package record knows what kickstart remembers about a machine: the changes that the scripts
// noted for each item, and the history of the runs.
package record

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode"

	"github.com/dpanic/os-kickstart/internal/modules"
)

// State says where the records are.
type State struct {
	User string // of the user who runs kickstart
	Root string // of the items whose whole script runs as root
}

// Default returns the folders of this machine and user.
func Default() (State, error) {
	state := os.Getenv("XDG_STATE_HOME")
	if !filepath.IsAbs(state) {
		home, err := os.UserHomeDir()
		if err != nil {
			return State{}, fmt.Errorf("no folder for the logs and records: %w", err)
		}
		state = filepath.Join(home, ".local", "state")
	}
	// Root must never take a list of files to delete from a folder that the user's other programs
	// can write to, so its records are apart.
	return State{User: filepath.Join(state, "kickstart"), Root: "/var/lib/kickstart"}, nil
}

// Dir returns the folder that the script of the item gets.
func (s State) Dir(m modules.Module) string {
	if m.Root {
		return s.Root
	}
	return s.User
}

// Changes returns what the script noted for the item, one line for each change, ready to print.
// It is empty when nothing was noted.
func (s State) Changes(m modules.Module) ([]string, error) {
	data, err := os.ReadFile(filepath.Join(s.Dir(m), "items", m.RecordID))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var changes []string
	for line := range strings.Lines(string(data)) {
		// The fields are separated by tabs, and nothing in a file may steer the terminal.
		line = strings.TrimSpace(strings.Map(func(r rune) rune {
			if unicode.IsPrint(r) {
				return r
			}
			return ' '
		}, line))
		if line != "" {
			changes = append(changes, line)
		}
	}
	return changes, nil
}

// Entry is one run of an item. It never holds what the user typed in.
type Entry struct {
	Time    time.Time `json:"time"`
	Version string    `json:"version"`
	ID      string    `json:"id"`
	Action  string    `json:"action"`
	Exit    int       `json:"exit"` // -1 when the script was stopped or did not start
	Log     string    `json:"log,omitempty"`
}

func (s State) historyFile() string { return filepath.Join(s.User, "history.jsonl") }

// Append adds the entries to the history.
func (s State) Append(entries ...Entry) error {
	var lines bytes.Buffer
	enc := json.NewEncoder(&lines)
	for _, e := range entries {
		if err := enc.Encode(e); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(s.User, 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(s.historyFile(), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = f.Write(lines.Bytes())
	return errors.Join(err, f.Close())
}

// Last returns the newest entry of every item. A line that cannot be read, such as one that was
// cut off by a full disk, is skipped.
func (s State) Last() (map[string]Entry, error) {
	data, err := os.ReadFile(s.historyFile())
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	last := map[string]Entry{}
	for line := range bytes.Lines(data) {
		var e Entry
		if json.Unmarshal(line, &e) == nil && e.ID != "" {
			last[e.ID] = e
		}
	}
	return last, nil
}
