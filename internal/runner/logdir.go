package runner

import (
	"fmt"
	"os"
	"path/filepath"
)

// LogDir returns the folder for the logs of a run: "logs" in the current directory, or
// the user's state folder when nothing can be written there.
func LogDir() (string, error) {
	dir, err := filepath.Abs("logs")
	if err == nil {
		if err = checkWritable(dir); err == nil {
			return dir, nil
		}
	}

	state := os.Getenv("XDG_STATE_HOME")
	if !filepath.IsAbs(state) {
		home, homeErr := os.UserHomeDir()
		if homeErr != nil {
			return "", fmt.Errorf("no folder for the logs: %w; %w", err, homeErr)
		}
		state = filepath.Join(home, ".local", "state")
	}
	dir = filepath.Join(state, "kickstart", "logs")
	if stateErr := checkWritable(dir); stateErr != nil {
		return "", fmt.Errorf("no folder for the logs: %w; %w", err, stateErr)
	}
	return dir, nil
}

func checkWritable(dir string) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".write-test-")
	if err != nil {
		return err
	}
	f.Close()
	return os.Remove(f.Name())
}
