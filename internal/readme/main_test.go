package main

import (
	"os"
	"strings"
	"testing"

	"github.com/dpanic/os-kickstart/v2/internal/modules"
)

func TestReadmeIsUpToDate(t *testing.T) {
	text, err := os.ReadFile("../../" + file)
	if err != nil {
		t.Fatal(err)
	}
	items, err := modules.Load(os.DirFS("../.."))
	if err != nil {
		t.Fatal(err)
	}
	want, err := update(string(text), items)
	if err != nil {
		t.Fatal(err)
	}
	if string(text) != want {
		t.Error("the tables in README.md do not match modules/*/module.json. Run: go generate")
	}
}

func TestUpdate(t *testing.T) {
	items := []modules.Module{
		{ID: "a", Label: "A", Readme: "Does a", Category: "optimization", OS: "linux"},
		{ID: "b", Label: "B", Readme: "Does b", Category: "installation", OS: "linux", Arch: "amd64"},
		{ID: "c", Label: "C", Readme: "Does c", Category: "installation", OS: "all"},
	}
	got, err := update("top\n"+begin+"old\n"+end+"bottom\n", items)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"top\n" + begin, end + "bottom\n", "**System** (Linux)\n", "| A | `a` | Does a |\n",
		"**Tools** (Linux and macOS, unless noted)\n", "| B | `b` | Does b *(Linux, only amd64)* |\n", "| C | `c` | Does c |\n",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("no %q in:\n%s", want, got)
		}
	}
	if strings.Contains(got, "old") {
		t.Error("the old table is still there")
	}
	for _, text := range []string{"no markers", begin + "no end", end + begin} {
		if _, err := update(text, items); err == nil {
			t.Errorf("%q: no error", text)
		}
	}
}
