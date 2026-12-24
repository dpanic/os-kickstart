package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"text/tabwriter"

	"github.com/dpanic/os-kickstart/v2/internal/detect"
	"github.com/dpanic/os-kickstart/v2/internal/engine"
	"github.com/dpanic/os-kickstart/v2/internal/modules"
	"github.com/dpanic/os-kickstart/v2/internal/record"
)

func printJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	return enc.Encode(v)
}

func (c Config) list(opt options) error {
	type item struct {
		ID          string `json:"id"`
		Label       string `json:"label"`
		Description string `json:"description"`
		Category    string `json:"category"`
		Subsection  string `json:"subsection"`
	}
	items := []item{}
	for _, m := range modules.ForMachine(c.Modules, c.OS, c.Arch) {
		items = append(items, item{m.ID, m.Label, m.Description, m.Category, m.Subsection})
	}
	if opt.json {
		return printJSON(c.Out, items)
	}
	table := tabwriter.NewWriter(c.Out, 0, 0, 3, ' ', 0)
	for _, it := range items {
		text := it.Label
		if it.Description != "" {
			text += ": " + it.Description
		}
		fmt.Fprintf(table, "%s\t%s\n", it.ID, text)
	}
	return table.Flush()
}

// itemStatus is what is known about an item. Changes and Last come from kickstart's own notes,
// the rest from the machine.
type itemStatus struct {
	ID        string        `json:"id"`
	Label     string        `json:"label"`
	Installed bool          `json:"installed"`
	Version   string        `json:"version,omitempty"`
	Latest    string        `json:"latest,omitempty"` // only when it is newer
	Changes   []string      `json:"changes,omitempty"`
	RecordErr string        `json:"recordError,omitempty"`
	Last      *record.Entry `json:"last,omitempty"`
}

func (c Config) status(ctx context.Context, opt options) error {
	items := modules.ForMachine(c.Modules, c.OS, c.Arch)
	if len(opt.ids) > 0 {
		var want []wanted
		for _, id := range opt.ids {
			want = append(want, wanted{id: id})
		}
		var err error
		if items, err = c.pick(want); err != nil {
			return err
		}
	}
	last, err := c.Engine.State.Last()
	if err != nil {
		return err
	}
	states := detect.All(ctx, items)
	all := make([]itemStatus, len(items))
	for i, m := range items {
		all[i] = itemStatus{ID: m.ID, Label: m.Label, Installed: states[i].Installed, Version: states[i].Version, Latest: states[i].Latest}
		if all[i].Changes, err = c.Engine.State.Changes(m); err != nil {
			all[i].RecordErr = err.Error()
		}
		if e, ok := last[m.ID]; ok {
			all[i].Last = &e
		}
	}
	if opt.json {
		return printJSON(c.Out, all)
	}

	table := tabwriter.NewWriter(c.Out, 0, 0, 3, ' ', 0)
	fmt.Fprintln(table, "ITEM\tON THIS MACHINE\tRECORD\tLAST RUN")
	for _, s := range all {
		fmt.Fprintf(table, "%s\t%s\t%s\t%s\n", s.ID, s.machine(), s.record(), s.lastRun())
	}
	if err := table.Flush(); err != nil || len(opt.ids) == 0 {
		return err
	}
	for _, s := range all {
		if s.Last != nil && s.Last.Log != "" {
			fmt.Fprintf(c.Out, "\n%s, log of the last run: %s\n", s.ID, s.Last.Log)
		}
		if len(s.Changes) > 0 {
			fmt.Fprintf(c.Out, "\n%s, what kickstart changed:\n", s.ID)
			for _, change := range s.Changes {
				fmt.Fprintf(c.Out, "    %s\n", change)
			}
		}
	}
	return nil
}

func (s itemStatus) machine() string {
	switch {
	case s.Latest != "":
		return fmt.Sprintf("%s, %s is out", s.Version, s.Latest)
	case s.Version != "":
		return s.Version
	case s.Installed:
		return "installed"
	}
	return "-"
}

func (s itemStatus) record() string {
	switch {
	case s.RecordErr != "":
		return "cannot be read"
	case len(s.Changes) == 0:
		return "-"
	}
	return count(len(s.Changes), "change")
}

func (s itemStatus) lastRun() string {
	if s.Last == nil {
		return "-"
	}
	text := s.Last.Action + " " + s.Last.Time.Local().Format("2006-01-02 15:04")
	switch s.Last.Exit {
	case 0:
		return text
	case -1:
		return text + ", stopped"
	case engine.ExitRefused:
		return text + ", refused"
	}
	return fmt.Sprintf("%s, failed (exit %d)", text, s.Last.Exit)
}

func count(n int, thing string) string {
	if n == 1 {
		return "1 " + thing
	}
	return fmt.Sprintf("%d %ss", n, thing)
}
