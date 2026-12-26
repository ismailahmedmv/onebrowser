package onecore

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/webtunnel/common/certiChainHashCalc"
	"golang.org/x/net/proxy"
)

// TestWebTunnelBridge runs a WebTunnel server (an HTTPS site that upgrades one
// secret path) and sends a web request through the engine's client, the way
// Tor would.
func TestWebTunnelBridge(t *testing.T) {
	tg := newTarget(t)
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/secret" || !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
			http.NotFound(w, r)
			return
		}
		c, buf, err := w.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		defer c.Close()
		io.WriteString(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
		// Play the bridge's Tor relay: forward to the web server.
		up, err := net.Dial("tcp", tg.Listener.Addr().String())
		if err != nil {
			return
		}
		defer up.Close()
		go io.Copy(up, buf)
		io.Copy(c, up)
	}))
	srv.Config.ErrorLog = log.New(io.Discard, "", 0)
	defer srv.Close()

	portsJSON, err := StartBridgeTransports(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer StopBridgeTransports()
	var ports map[string]int
	json.Unmarshal([]byte(portsJSON), &ports)
	if len(ports) != len(BridgeTransports) {
		t.Fatalf("ports %v", ports)
	}
	for _, name := range BridgeTransports {
		if ports[name] == 0 {
			t.Fatalf("%s not started: %v", name, ports)
		}
	}
	again, _ := StartBridgeTransports(t.TempDir())
	if again != portsJSON {
		t.Fatalf("second start changed ports: %s vs %s", again, portsJSON)
	}

	// Tor passes the bridge's arguments in the SOCKS user name.
	client := func(path string, pin []byte) *http.Client {
		args := "url=https://bridge.test/" + path + ";addr=" + srv.Listener.Addr().String() +
			";cert=" + base64.StdEncoding.EncodeToString(pin)
		d, err := proxy.SOCKS5("tcp", "127.0.0.1:"+strconv.Itoa(ports["webtunnel"]),
			&proxy.Auth{User: args, Password: "\x00"}, proxy.Direct)
		if err != nil {
			t.Fatal(err)
		}
		return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
			Dial: func(_, _ string) (net.Conn, error) { return d.Dial("tcp", "192.0.2.10:443") },
		}}
	}
	pin := certiChainHashCalc.GenerateCertChainHash([][]byte{srv.Certificate().Raw})
	// Often enough to meet the random greetings that need a second try.
	for range 40 {
		body, err := fetch(client("secret", pin), "http://bridge.test/webtunnel")
		if err != nil || body != "hello /webtunnel" {
			t.Fatalf("webtunnel: %q %v", body, err)
		}
	}

	// Neither another certificate nor another path may get through.
	hits := tg.hits.Load()
	if _, err := fetch(client("secret", make([]byte, 32)), "http://bridge.test/bad"); err == nil {
		t.Fatal("wrong certificate worked")
	}
	if _, err := fetch(client("other", pin), "http://bridge.test/bad"); err == nil {
		t.Fatal("wrong path worked")
	}
	if tg.hits.Load() != hits {
		t.Fatal("a refused bridge reached the target")
	}
}

func TestParseBridgeLines(t *testing.T) {
	in := `
# from bridges.torproject.org
Bridge snowflake 192.0.2.3:80 0123456789ABCDEF0123456789ABCDEF01234567 url=https://x/
webtunnel [2001:db8::2]:443 0123456789ABCDEF0123456789ABCDEF01234567 url=https://example.com/path ver=0.0.1

192.0.2.20:9001 0123456789ABCDEF0123456789ABCDEF01234567
`
	out, err := ParseBridgeLines(in)
	if err != nil {
		t.Fatal(err)
	}
	var lines []string
	json.Unmarshal([]byte(out), &lines)
	if len(lines) != 3 || !strings.HasPrefix(lines[0], "snowflake 192.0.2.3:80") || !strings.HasPrefix(lines[2], "192.0.2.20:9001") {
		t.Fatalf("%q", lines)
	}
	for _, bad := range []string{"", "# nothing", "vmess 1.2.3.4:1 x", "snowflake nothost url=x",
		// Transports the engine leaves out.
		"obfs4 192.0.2.10:443 FP cert=abc iat-mode=0", "meek_lite 192.0.2.20:80 FP url=https://x/"} {
		if _, err := ParseBridgeLines(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

func TestTorrcOptions(t *testing.T) {
	out, err := TorrcOptions("DE", "", "")
	if err != nil || out != "ExitNodes {de}\nStrictNodes 1" {
		t.Fatalf("%q %v", out, err)
	}
	bridges := `["webtunnel 192.0.2.10:443 FP url=https://y/z","snowflake 192.0.2.3:80 FP url=https://x/","192.0.2.20:9001 FP"]`
	out, err = TorrcOptions("", bridges, `{"snowflake":4002,"webtunnel":4003}`)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"UseBridges 1",
		"Bridge webtunnel 192.0.2.10:443 FP url=https://y/z",
		"Bridge snowflake 192.0.2.3:80 FP url=https://x/",
		"Bridge 192.0.2.20:9001 FP",
		"ClientTransportPlugin snowflake socks5 127.0.0.1:4002",
		"ClientTransportPlugin webtunnel socks5 127.0.0.1:4003",
	}
	if out != strings.Join(want, "\n") {
		t.Fatalf("got\n%s", out)
	}
	if _, err := TorrcOptions("", bridges, `{}`); err == nil {
		t.Fatal("bridges without running transports accepted")
	}
	if _, err := TorrcOptions("d1", "", ""); err == nil {
		t.Fatal("bad country accepted")
	}
	// A saved obfs4 bridge gives an error, never Tor without the bridge.
	if _, err := TorrcOptions("", `["obfs4 192.0.2.10:443 FP cert=abc iat-mode=0"]`, `{"snowflake":4002,"webtunnel":4003}`); err == nil {
		t.Fatal("obfs4 bridge accepted")
	}
	if _, err := TorrcOptions("", `["snowflake 1.2.3.4:1 x\nExitNodes {us}"]`, `{"snowflake":1}`); err == nil {
		t.Fatal("line break in a bridge accepted")
	}
}
