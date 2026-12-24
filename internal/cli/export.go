package cli

import (
	"context"
	"fmt"
	"strings"

	"github.com/dpanic/os-kickstart/v2/internal/detect"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

// export prints a profile with the items that are on this machine.
func (c Config) export(ctx context.Context) {
	var found []modules.Module
	var unknown, webhook []string
	for _, m := range modules.ForMachine(c.Modules, c.OS, c.Arch) {
		changes, err := c.Engine.State.Changes(m)
		switch {
		case detect.Applied(m) || len(changes) > 0:
			found = append(found, m)
			if modules.AnyNeeds([]modules.Module{m}, modules.InputWebhook) {
				webhook = append(webhook, m.ID)
			}
		case err != nil || m.Installed == (modules.Installed{}):
			unknown = append(unknown, m.ID)
		}
	}

	fmt.Fprintf(c.Out, "# What is on this machine, by kickstart %s. For the next one:\n# kickstart run --profile FILE\n", c.Engine.Version)
	if len(unknown) > 0 {
		fmt.Fprintf(c.Out, "# Not known, add it yourself if you want it: %s\n", strings.Join(unknown, ", "))
	}
	if len(webhook) > 0 {
		fmt.Fprintf(c.Out, "# The Slack address is a secret and not in here, set KICKSTART_WEBHOOK for: %s\n", strings.Join(webhook, ", "))
	}
	fmt.Fprintln(c.Out)
	for _, m := range found {
		fmt.Fprintln(c.Out, m.ID)
	}
	if !modules.AnyNeeds(found, modules.InputGitIdentity) {
		return
	}
	fmt.Fprintln(c.Out)
	for _, key := range []string{"name", "email"} {
		value := strings.TrimSpace(gitConfig(ctx, "user."+key)())
		// readProfile would take the rest of such a value for a comment.
		if value != "" && !commentRe.MatchString(value) {
			fmt.Fprintf(c.Out, "git.%s = %s\n", key, value)
		}
	}
}
