// Package modulestest makes items with fake scripts for tests.
package modulestest

import (
	"encoding/json"
	"path"
	"testing"
	"testing/fstest"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

// New returns the files of a program that has the given items, and the items as it loads them.
// An item needs only an id. The body of its script is scripts[<folder of the script>], which is
// the id when the item names no script.
func New(t testing.TB, scripts map[string]string, items ...modules.Module) (fstest.MapFS, []modules.Module) {
	t.Helper()
	assets := fstest.MapFS{}
	defs := map[string][]modules.Module{}
	for i, m := range items {
		m.Order = i + 1
		if m.Script == "" {
			m.Script = m.ID + "/run.sh"
		}
		if m.Label == "" {
			m.Label = "Module " + m.ID
		}
		m.Readme, m.Category = "A test.", "optimization"
		if m.OS == "" {
			m.OS = "all"
		}
		dir := path.Dir(m.Script)
		defs[dir] = append(defs[dir], m)
		assets["modules/"+m.Script] = &fstest.MapFile{Data: []byte("#!/bin/bash\n" + scripts[dir])}
	}
	for dir, mods := range defs {
		data, err := json.Marshal(mods)
		if err != nil {
			t.Fatal(err)
		}
		assets["modules/"+dir+"/module.json"] = &fstest.MapFile{Data: data}
	}
	loaded, err := modules.Load(assets)
	if err != nil {
		t.Fatal(err)
	}
	return assets, loaded
}
