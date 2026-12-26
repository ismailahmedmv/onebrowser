package onecore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	pt "gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/goptlib"
	"gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird/transports/base"
	"gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird/transports/snowflake"
	"gitlab.torproject.org/tpo/anti-censorship/pluggable-transports/lyrebird/transports/webtunnel"
)

// Tor bridges. Tor itself comes from the platform library (Tor.framework on
// iOS, tor-android); the pluggable transports that disguise its traffic
// (Snowflake and WebTunnel) run here, because an app can hold only one Go
// library. Tor reaches each one with a line like
//
//	ClientTransportPlugin snowflake socks5 127.0.0.1:PORT
//
// lyrebird's other transports stay out: its meek and its obfs4 key code are
// GPL-3.0, and importing lyrebird/transports would link them (deps_test.go).

// BridgeTransports are the transports the engine can run.
var BridgeTransports = []string{"snowflake", "webtunnel"}

func bridgeTransport(name string) base.Transport {
	switch name {
	case "snowflake":
		return new(snowflake.Transport)
	case "webtunnel":
		return webtunnel.Transport
	}
	return nil
}

type bridgeRunner struct {
	mu        sync.Mutex
	listeners map[string]*pt.SocksListener
	conns     sync.Map
	wg        sync.WaitGroup
}

var bridges = &bridgeRunner{}

// StartBridgeTransports starts the transports Tor needs and returns their
// ports as JSON, e.g. {"snowflake":40123,"webtunnel":40124}. stateDir is a
// folder the app owns, for transports that keep small state files.
// Calling it again returns the ports already running.
func StartBridgeTransports(stateDir string) (string, error) {
	ports, err := bridges.start(stateDir, nil)
	if err != nil {
		return "", err
	}
	b, _ := json.Marshal(ports)
	return string(b), nil
}

// StopBridgeTransports closes the transports.
func StopBridgeTransports() { bridges.stop() }

func (b *bridgeRunner) start(stateDir string, dial base.DialFunc) (map[string]int, error) {
	if dial == nil {
		d := &net.Dialer{Timeout: 20 * time.Second, KeepAlive: 30 * time.Second}
		dial = d.Dial
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.listeners == nil {
		b.listeners = map[string]*pt.SocksListener{}
	}
	ports := map[string]int{}
	for _, name := range BridgeTransports {
		if l, ok := b.listeners[name]; ok {
			ports[name] = l.Addr().(*net.TCPAddr).Port
			continue
		}
		t := bridgeTransport(name)
		if t == nil {
			continue
		}
		factory, err := t.ClientFactory(stateDir)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", name, err)
		}
		l, err := pt.ListenSocks("tcp", "127.0.0.1:0")
		if err != nil {
			return nil, err
		}
		b.listeners[name] = l
		ports[name] = l.Addr().(*net.TCPAddr).Port
		b.wg.Add(1)
		go b.accept(l, factory, dial)
	}
	return ports, nil
}

func (b *bridgeRunner) accept(l *pt.SocksListener, f base.ClientFactory, dial base.DialFunc) {
	defer b.wg.Done()
	for {
		conn, err := l.AcceptSocks()
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				continue
			}
			if errors.Is(err, net.ErrClosed) {
				return
			}
			// A bad handshake from one client, or too many open files; keep
			// serving, without spinning.
			time.Sleep(10 * time.Millisecond)
			continue
		}
		b.conns.Store(conn, struct{}{})
		go func() {
			defer b.conns.Delete(conn)
			defer conn.Close()
			args, err := f.ParseArgs(&conn.Req.Args)
			if err != nil {
				conn.Reject()
				return
			}
			remote, err := dialBridge(f, conn.Req.Target, dial, args)
			if err != nil {
				conn.Reject()
				return
			}
			defer remote.Close()
			if err := conn.Grant(nil); err != nil {
				return
			}
			done := make(chan struct{}, 2)
			go func() { io.Copy(remote, conn); done <- struct{}{} }()
			go func() { io.Copy(conn, remote); done <- struct{}{} }()
			<-done
		}()
	}
}

// WebTunnel's greeting is random, to blend in. Some are ones its TLS library
// can't finish when the server picks X25519MLKEM768 (about one in ten), and Tor
// would then wait before it tries again. A new try has a new greeting.
func dialBridge(f base.ClientFactory, target string, dial base.DialFunc, args any) (net.Conn, error) {
	for try := 1; ; try++ {
		// The library leaves its connection open when the greeting fails.
		var opened []net.Conn
		c, err := f.Dial("tcp", target, func(network, address string) (net.Conn, error) {
			c, err := dial(network, address)
			if err == nil {
				opened = append(opened, c)
			}
			return c, err
		}, args)
		if err == nil {
			return c, nil
		}
		for _, c := range opened {
			c.Close()
		}
		if try == 5 || !strings.Contains(err.Error(), "unsupported curve") {
			return nil, err
		}
	}
}

func (b *bridgeRunner) stop() {
	b.mu.Lock()
	for name, l := range b.listeners {
		l.Close()
		delete(b.listeners, name)
	}
	b.mu.Unlock()
	b.conns.Range(func(k, _ any) bool {
		k.(*pt.SocksConn).Close()
		return true
	})
	b.wg.Wait()
}

// --- Getting bridges ----------------------------------------------------------

var moatAPI = "https://bridges.torproject.org/moat/circumvention"

// BuiltinBridges asks the Tor Project for its current built-in bridges and
// returns them as JSON: {"snowflake":["snowflake 192.0.2.3:80 FP url=...", ...], ...}.
// The list can hold types the engine doesn't run; the apps pick by type.
// The app keeps a bundled copy for when this site is blocked.
func BuiltinBridges() (string, error) {
	return builtinBridges(providerClient, 20*time.Second)
}

// BuiltinBridgesThroughTor asks the same over Tor, by its SOCKS port. The apps
// use this when they ask by themselves, because asking openly would show the
// network that this person uses bridges.
func BuiltinBridgesThroughTor(socksPort int) (string, error) {
	tor := &url.URL{Scheme: "socks5h", User: url.UserPassword("bridges", "x"), Host: net.JoinHostPort("127.0.0.1", strconv.Itoa(socksPort))}
	t := &http.Transport{Proxy: http.ProxyURL(tor), DisableKeepAlives: true}
	return builtinBridges(&http.Client{Transport: t}, time.Minute)
}

func builtinBridges(client *http.Client, timeout time.Duration) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	var out map[string][]string
	if err := moatPost(ctx, client, "/builtin", map[string]any{}, &out); err != nil {
		return "", err
	}
	if len(out) == 0 {
		return "", errors.New("the Tor Project sent no bridges")
	}
	b, _ := json.Marshal(out)
	return string(b), nil
}

// RecommendedBridges asks the Tor Project which bridges work in a country
// (two-letter code, or "" to let them guess) and returns a JSON list of
// bridge lines, or "[]" when Tor should work without bridges there.
func RecommendedBridges(country string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	req := map[string]any{"transports": BridgeTransports}
	if country != "" {
		req["country"] = strings.ToLower(country)
	}
	var resp struct {
		Settings []struct {
			Bridges struct {
				Type    string   `json:"type"`
				Source  string   `json:"source"`
				Strings []string `json:"bridge_strings"`
			} `json:"bridges"`
		} `json:"settings"`
		Errors []struct {
			Code   int    `json:"code"`
			Detail string `json:"detail"`
		} `json:"errors"`
	}
	if err := moatPost(ctx, providerClient, "/settings", req, &resp); err != nil {
		return "", err
	}
	if len(resp.Errors) > 0 {
		return "", errors.New(resp.Errors[0].Detail)
	}
	lines := []string{}
	for _, s := range resp.Settings {
		lines = append(lines, s.Bridges.Strings...)
	}
	b, _ := json.Marshal(lines)
	return string(b), nil
}

func moatPost(ctx context.Context, client *http.Client, path string, body any, out any) error {
	data, _ := json.Marshal(body)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, moatAPI+path, bytes.NewReader(data))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/vnd.api+json")
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("couldn't reach the Tor Project: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("the Tor Project answered %s", resp.Status)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(out)
}

// ParseBridgeLines tidies bridge lines the user pasted (from
// bridges.torproject.org, email or Telegram) and returns them as a JSON list.
// Lines may start with "Bridge "; blank lines and comments are dropped.
func ParseBridgeLines(text string) (string, error) {
	var out []string
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		line = strings.TrimSpace(strings.TrimPrefix(line, "Bridge "))
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		fields := strings.Fields(line)
		addrIdx := 0
		known := false
		for _, t := range BridgeTransports {
			if fields[0] == t {
				known = true
			}
		}
		if known {
			addrIdx = 1
		} else if strings.Contains(fields[0], ":") {
			addrIdx = 0 // plain bridge: "1.2.3.4:443 FINGERPRINT"
		} else {
			return "", fmt.Errorf("bridges of type %q aren't supported", fields[0])
		}
		if len(fields) <= addrIdx {
			return "", fmt.Errorf("bridge line %q has no address", line)
		}
		if _, _, err := net.SplitHostPort(fields[addrIdx]); err != nil {
			return "", fmt.Errorf("bridge line %q has a bad address", line)
		}
		out = append(out, strings.Join(fields, " "))
	}
	if len(out) == 0 {
		return "", errors.New("no bridge lines found")
	}
	b, _ := json.Marshal(out)
	return string(b), nil
}

// TorrcOptions builds the Tor settings for the app's Tor library from the
// user's choices, one "Key Value" per line. exitCountry is a two-letter code
// or "". bridgesJSON is a list of bridge lines; transportPortsJSON comes from
// StartBridgeTransports.
func TorrcOptions(exitCountry, bridgesJSON, transportPortsJSON string) (string, error) {
	var lines []string
	if exitCountry != "" {
		cc := strings.ToLower(strings.TrimSpace(exitCountry))
		if len(cc) != 2 || strings.Trim(cc, "abcdefghijklmnopqrstuvwxyz") != "" {
			return "", fmt.Errorf("%q isn't a country code", exitCountry)
		}
		lines = append(lines, "ExitNodes {"+cc+"}", "StrictNodes 1")
	}
	var bridgeLines []string
	if bridgesJSON != "" {
		if err := json.Unmarshal([]byte(bridgesJSON), &bridgeLines); err != nil {
			return "", fmt.Errorf("bridges: %w", err)
		}
	}
	if len(bridgeLines) > 0 {
		ports := map[string]int{}
		if transportPortsJSON != "" {
			if err := json.Unmarshal([]byte(transportPortsJSON), &ports); err != nil {
				return "", fmt.Errorf("transport ports: %w", err)
			}
		}
		used := map[string]bool{}
		lines = append(lines, "UseBridges 1")
		for _, l := range bridgeLines {
			if strings.ContainsAny(l, "\r\n") {
				return "", errors.New("a bridge line has a line break")
			}
			fields := strings.Fields(l)
			if len(fields) == 0 {
				return "", errors.New("a bridge line is empty")
			}
			t := fields[0]
			if _, isTransport := ports[t]; isTransport || contains(BridgeTransports, t) {
				if ports[t] == 0 {
					return "", fmt.Errorf("the %s transport isn't running", t)
				}
				used[t] = true
			} else if !strings.Contains(t, ":") {
				// Neither a transport the engine has nor an address: Tor
				// would refuse the whole configuration.
				return "", fmt.Errorf("bridges of type %q aren't supported", t)
			}
			lines = append(lines, "Bridge "+l)
		}
		for _, t := range BridgeTransports {
			if used[t] {
				lines = append(lines, fmt.Sprintf("ClientTransportPlugin %s socks5 127.0.0.1:%d", t, ports[t]))
			}
		}
	}
	return strings.Join(lines, "\n"), nil
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
