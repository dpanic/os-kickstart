package cli

import (
	"fmt"
	"os"
	"regexp"
	"strings"

	"github.com/dpanic/os-kickstart/v2/internal/engine"
)

var commentRe = regexp.MustCompile(`(^|\s)#.*`)

// readProfile reads the items and the git identity from a file.
func readProfile(path string) ([]wanted, engine.Inputs, error) {
	var in engine.Inputs
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, in, usagef("profile: %v", err)
	}
	var items []wanted
	n := 0
	for line := range strings.Lines(string(data)) {
		n++
		at := fmt.Sprintf("%s:%d: ", path, n)
		line = strings.TrimSpace(commentRe.ReplaceAllString(strings.TrimSpace(line), ""))
		if line == "" {
			continue
		}
		key, value, isSetting := strings.Cut(line, "=")
		if !isSetting {
			items = append(items, wanted{id: line, from: at})
			continue
		}
		key, value = strings.TrimSpace(key), strings.TrimSpace(value)
		switch key {
		case "git.name":
			in.Name = value
		case "git.email":
			in.Email = value
		default:
			// The value may be a secret that somebody put here by mistake.
			return nil, in, usagef("%sunknown setting %q; a profile knows git.name and git.email", at, key)
		}
		if value == "" {
			return nil, in, usagef("%s%s has no value", at, key)
		}
	}
	return items, in, nil
}
