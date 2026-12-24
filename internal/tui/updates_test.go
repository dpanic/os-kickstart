package tui

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestGetLatestGoVersion(t *testing.T) {
	t.Parallel()
	if strings.Contains(goReleasesURL, "include=all") {
		t.Error("the list of all versions starts with release candidates")
	}
	files := strings.Repeat(`{"filename":"go.tar.gz","version":"go9.9.9"},`, 100)
	for name, tc := range map[string]struct{ body, want string }{
		"two stable":        {`[{"version":"go1.27.5","stable":true,"files":[` + strings.TrimSuffix(files, ",") + `]},{"version":"go1.26.12","stable":true}]`, "1.27.5"},
		"candidate first":   {`[{"version":"go1.28rc1","stable":false},{"version":"go1.27.5","stable":true}]`, "1.27.5"},
		"nothing":           {`[]`, ""},
		"not a list at all": {`<html>`, ""},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(tc.body))
		}))
		if got := getLatestGoVersion(t.Context(), srv.URL); got != tc.want {
			t.Errorf("%s: %q, want %q", name, got, tc.want)
		}
		srv.Close()
	}
}

func TestNewer(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		a, b string
		want bool
	}{
		{"1.27.5", "1.27.4", true},
		{"1.27.10", "1.27.9", true},
		{"1.27.5", "1.27.5", false},
		{"1.27.4", "1.27.5", false},
		{"1.26.12", "1.27.0", false},
		{"", "1.27.5", false},
	} {
		if got := newer(tc.a, tc.b); got != tc.want {
			t.Errorf("newer(%q, %q) = %v", tc.a, tc.b, got)
		}
	}
}
