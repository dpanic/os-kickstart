package modules_test

import (
	"strings"
	"testing"
)

// The desktop must stay out of swap, and the drop-in must leave with the module.
func TestGnomeSliceDropIn(t *testing.T) {
	t.Parallel()
	conf := stripConfComments(readRepoFile(t, "modules", "gnome", "10-kickstart-desktop.conf"))
	for _, want := range []string{"[Slice]", "MemorySwapMax=0", "CPUWeight=1000"} {
		if !strings.Contains(conf, want) {
			t.Errorf("10-kickstart-desktop.conf lacks %s", want)
		}
	}

	script := readRepoFile(t, "modules", "gnome", "optimize.sh")
	revert, install, ok := strings.Cut(script, "KEEP_EXTENSIONS=(")
	if !ok {
		t.Fatal("optimize.sh: KEEP_EXTENSIONS not found")
	}
	if !strings.Contains(install, `10-kickstart-desktop.conf" "$SLICE_DROPIN"`) {
		t.Error("optimize.sh never installs the session.slice drop-in")
	}
	if !strings.Contains(revert, `rm -f "$SLICE_DROPIN"`) {
		t.Error("uninstall leaves the session.slice drop-in behind")
	}
}
