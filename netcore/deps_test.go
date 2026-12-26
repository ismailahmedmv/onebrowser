package onecore

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

const lyrebird = "gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird"

// The apps must not contain GPL code. Xray and sing-box pull in GPL parts, so
// Xray is allowed only in tests, as the reference server. Of lyrebird, only
// Snowflake and WebTunnel are linked: its meek transport and the key code its
// obfs4 uses are GPL-3.0. This lists what each app's build really links, with
// gomobile's build tags. tools/build_licenses.py checks every file's header.
func TestAppsDontContainGPL(t *testing.T) {
	goTool, err := exec.LookPath("go")
	if err != nil {
		t.Skip("needs the go tool")
	}
	for _, target := range []struct{ os, arch, tags, pkg string }{
		{"ios", "arm64", "ios", "."},
		{"darwin", "arm64", "ios,maccatalyst", "."},
		{"android", "arm64", "", "."},
		{"android", "arm", "", "."},
		{"android", "amd64", "", "."},
		{"windows", "amd64", "", "./cmd/onecore-host"},
		{"windows", "arm64", "", "./cmd/onecore-host"},
	} {
		cmd := exec.Command(goTool, "list", "-deps", "-tags", target.tags, target.pkg)
		cmd.Env = append(os.Environ(), "GOOS="+target.os, "GOARCH="+target.arch, "CGO_ENABLED=0", "GOFLAGS=")
		var stderr strings.Builder
		cmd.Stderr = &stderr
		out, err := cmd.Output()
		if err != nil {
			t.Errorf("%s/%s: %v\n%s", target.os, target.arch, err, stderr.String())
			continue
		}
		if !strings.Contains(string(out), "github.com/refraction-networking/utls") {
			t.Errorf("%s/%s: the list looks incomplete", target.os, target.arch)
		}
		for _, pkg := range strings.Fields(string(out)) {
			for _, banned := range []string{"github.com/xtls/", "github.com/sagernet/", "github.com/v2fly/",
				lyrebird + "/internal/x25519ell2", lyrebird + "/transports/meeklite", lyrebird + "/transports/obfs4"} {
				if strings.HasPrefix(pkg, banned) {
					t.Errorf("%s/%s contains %s", target.os, target.arch, pkg)
				}
			}
		}
	}
}
