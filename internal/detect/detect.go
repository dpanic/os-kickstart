// Package detect finds out which items are on this machine, and in which version.
package detect

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

// State is what this machine says about an item.
type State struct {
	Installed bool
	Version   string // empty when it is not known
	Latest    string // set only when it is newer than Version
}

// All looks at every item at the same time, for a few seconds at most.
func All(ctx context.Context, mods []modules.Module) []State {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()

	states := make([]State, len(mods))
	var wg sync.WaitGroup
	for i, m := range mods {
		wg.Go(func() { states[i] = check(ctx, m) })
	}
	wg.Wait()
	return states
}

func check(ctx context.Context, m modules.Module) State {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	st := State{Installed: Applied(m)}
	if m.Update == nil {
		if m.Installed.Cmd != "" && st.Installed {
			st.Version = tryGetVersion(ctx, m.Installed.Cmd)
		}
		return st
	}
	st.Version = installedVersion(ctx, m.Update.Command, regexp.MustCompile(m.Update.Pattern))
	if st.Version == "" {
		return st
	}
	st.Installed = true
	var latest string
	if repo, ok := strings.CutPrefix(m.Update.Source, modules.SourceGitHub); ok {
		latest = getLatestGitHubVersion(ctx, repo)
	} else {
		latest = getLatestGoVersion(ctx, goReleasesURL)
	}
	if newer(latest, st.Version) {
		st.Latest = latest
	}
	return st
}

// Applied reports whether the item left its trace on this machine. It needs no network.
func Applied(m modules.Module) bool {
	switch {
	case m.Installed.Cmd != "":
		return Found(m.Installed.Cmd)
	case m.Installed.File != "":
		_, err := os.Stat(os.ExpandEnv(m.Installed.File))
		return err == nil
	case m.Installed.Grep != nil:
		data, err := os.ReadFile(os.ExpandEnv(m.Installed.Grep.File))
		return err == nil && strings.Contains(string(data), m.Installed.Grep.Text)
	}
	return false
}

// Found reports whether a command is on this machine.
func Found(cmd string) bool {
	_, err := exec.LookPath(cmd)
	return err == nil
}

// tryGetVersion runs `cmd --version` and extracts a semver from the output.
func tryGetVersion(ctx context.Context, cmd string) string {
	ctx2, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	c := exec.CommandContext(ctx2, cmd, "--version")
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	out, err := c.CombinedOutput()
	if err != nil {
		return ""
	}
	re := regexp.MustCompile(`(\d+\.\d+[\.\d]*)`)
	if m := re.FindString(string(out)); m != "" {
		return m
	}
	return ""
}

// goReleasesURL lists the supported stable releases, newest first, without release candidates.
const goReleasesURL = "https://go.dev/dl/?mode=json"

// getLatestGoVersion returns the newest stable version in the release list at url.
func getLatestGoVersion(ctx context.Context, url string) string {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return ""
	}
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()

	var releases []struct {
		Version string `json:"version"`
		Stable  bool   `json:"stable"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&releases); err != nil {
		return ""
	}
	latest := ""
	for _, r := range releases {
		if v := strings.TrimPrefix(r.Version, "go"); r.Stable && newer(v, latest) {
			latest = v
		}
	}
	return latest
}

// newer reports whether version a, such as "1.27.5", comes after b. An empty version is the oldest.
func newer(a, b string) bool {
	return slices.Compare(versionParts(a), versionParts(b)) > 0
}

func versionParts(v string) []int {
	if v == "" {
		return nil
	}
	var parts []int
	for _, s := range strings.Split(v, ".") {
		n, err := strconv.Atoi(s)
		if err != nil {
			return nil
		}
		parts = append(parts, n)
	}
	return parts
}

func installedVersion(ctx context.Context, cmd []string, re *regexp.Regexp) string {
	c := exec.CommandContext(ctx, cmd[0], cmd[1:]...)
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	out, err := c.CombinedOutput()
	if err != nil {
		return ""
	}

	matches := re.FindStringSubmatch(string(out))
	if len(matches) < 2 {
		return ""
	}
	return matches[1]
}

// getLatestGitHubVersion performs an HTTP HEAD to the releases/latest
// endpoint, stops at the 302 redirect, and extracts the version tag
// from the Location header.
func getLatestGitHubVersion(ctx context.Context, repo string) string {
	url := fmt.Sprintf("https://github.com/%s/releases/latest", repo)

	client := &http.Client{
		Timeout: 5 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodHead, url, nil)
	if err != nil {
		return ""
	}

	resp, err := client.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()

	loc := resp.Header.Get("Location")
	if loc == "" {
		return ""
	}

	parts := strings.Split(loc, "/")
	if len(parts) == 0 {
		return ""
	}

	tag := parts[len(parts)-1]
	// Extract semver from tag — handles "v1.2.3", "go1.22.0", plain "1.2.3"
	re := regexp.MustCompile(`(\d+\.\d+\.\d+)`)
	if m := re.FindString(tag); m != "" {
		return m
	}
	return ""
}
