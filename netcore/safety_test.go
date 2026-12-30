package onecore

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

// Each test here keeps one way of leaking traffic, hanging or crashing closed.

func apply(t *testing.T, x *Engine, cfg *Config) {
	t.Helper()
	b, _ := json.Marshal(cfg)
	if err := x.Update(string(b)); err != nil {
		t.Fatal(err)
	}
}

func proxyAuthHeader(user string) string {
	return "Proxy-Authorization: Basic " + base64.StdEncoding.EncodeToString([]byte(user+":"+testToken)) + "\r\n"
}

func dialEngine(t *testing.T, port int) (net.Conn, *bufio.Reader) {
	t.Helper()
	c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.SetDeadline(time.Now().Add(10 * time.Second))
	return c, bufio.NewReader(c)
}

// openTunnel makes a CONNECT tunnel to addr that then stays idle.
func openTunnel(t *testing.T, port int, user, addr string) net.Conn {
	t.Helper()
	c, br := dialEngine(t, port)
	io.WriteString(c, "CONNECT "+addr+" HTTP/1.1\r\nHost: "+addr+"\r\n"+proxyAuthHeader(user)+"\r\n")
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("CONNECT: %v %v", resp, err)
	}
	return c
}

func getThrough(t *testing.T, c net.Conn, br *bufio.Reader, user, u string) string {
	t.Helper()
	io.WriteString(c, "GET "+u+" HTTP/1.1\r\nHost: x\r\n"+proxyAuthHeader(user)+"\r\n")
	resp, err := http.ReadResponse(br, nil)
	if err != nil {
		t.Fatalf("GET %s: %v", u, err)
	}
	b, _ := io.ReadAll(resp.Body)
	return string(b)
}

// silentServer accepts connections and never answers.
func silentServer(t *testing.T) (port int, accepted *atomic.Int64) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	accepted = &atomic.Int64{}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			t.Cleanup(func() { c.Close() })
			accepted.Add(1)
		}
	}()
	return l.Addr().(*net.TCPAddr).Port, accepted
}

func waitFor(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); !ok(); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("timed out: %s", what)
		}
	}
}

func quickly(t *testing.T, what string, f func()) {
	t.Helper()
	start := time.Now()
	f()
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("%s took %v", what, d)
	}
}

func TestMovedRouteClosesOpenTunnels(t *testing.T) {
	tg := newTarget(t)
	tor := newFakeSocks(t)
	cfg := baseConfig()
	cfg.TorSocksPort = tor.port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor})
	x, port := startEngine(t, cfg, nil)
	addr := tg.Listener.Addr().String()
	moved := openTunnel(t, port, AppUser, addr)
	stays := openTunnel(t, port, "direct", addr)

	// An unrelated change leaves both alone.
	cfg.Profiles[0].Name = "Renamed"
	apply(t, x, cfg)
	cfg.AppProfile = "tor"
	b := bufio.NewReader(moved)
	io.WriteString(moved, "GET /1 HTTP/1.1\r\nHost: x\r\n\r\n")
	if resp, err := http.ReadResponse(b, nil); err != nil {
		t.Fatalf("an unrelated change closed the tunnel: %v", err)
	} else {
		io.Copy(io.Discard, resp.Body)
	}

	apply(t, x, cfg)
	moved.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := b.ReadByte(); err == nil || os.IsTimeout(err) {
		t.Fatalf("the tab moved to Tor but its direct connection stayed open (%v)", err)
	}
	io.WriteString(stays, "GET /2 HTTP/1.1\r\nHost: x\r\n\r\n")
	if _, err := http.ReadResponse(bufio.NewReader(stays), nil); err != nil {
		t.Fatalf("a connection whose route didn't change was closed: %v", err)
	}
}

func TestPlainHTTPFollowsRouteAndSignIn(t *testing.T) {
	tg := newTarget(t)
	tor := newFakeSocks(t)
	cfg := baseConfig()
	cfg.TorSocksPort = tor.port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor}, Profile{ID: "tor2", Kind: KindTor})
	x, port := startEngine(t, cfg, nil)
	c, br := dialEngine(t, port)
	getThrough(t, c, br, AppUser, tg.URL+"/1")
	if n := len(tor.seen()); n != 0 {
		t.Fatal("the first request went through Tor")
	}
	cfg.AppProfile = "tor"
	apply(t, x, cfg)
	// Same web view connection, new route.
	getThrough(t, c, br, AppUser, tg.URL+"/2")
	if seen := tor.seen(); len(seen) != 1 {
		t.Fatalf("after moving to Tor the request reused the direct connection (Tor saw %v)", seen)
	}
	// Same web view connection, another sign-in.
	getThrough(t, c, br, "tor2", tg.URL+"/3")
	if seen := tor.seen(); len(seen) != 2 || seen[1] != "onebrowser-tor2" {
		t.Fatalf("the second sign-in used the first one's connection (Tor saw %v)", seen)
	}
}

func TestStopAndUpdateDontHang(t *testing.T) {
	tg := newTarget(t)
	silent, accepted := silentServer(t)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "s5", Kind: KindSOCKS5, Host: "127.0.0.1", Port: silent},
		Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: silent, Username: "u", Password: "p"},
	)
	x, port := startEngine(t, cfg, nil)
	openTunnel(t, port, "direct", tg.Listener.Addr().String())
	for i, id := range []string{"s5", "ssh"} {
		c, _ := dialEngine(t, port)
		io.WriteString(c, "CONNECT a.test:443 HTTP/1.1\r\nHost: a.test:443\r\n"+proxyAuthHeader(id)+"\r\n")
		waitFor(t, id, func() bool { return accepted.Load() == int64(i+1) })
	}
	// The apps do this on their main thread.
	cfg.Profiles[2].Username = "other"
	quickly(t, "Update while an SSH server doesn't answer", func() { apply(t, x, cfg) })
	quickly(t, "Stop with open connections", x.Stop)
}

func TestNothingDialsAfterStop(t *testing.T) {
	tg := newTarget(t)
	x, _ := startEngine(t, baseConfig(), nil)
	e := x.e
	x.Stop()
	if _, err := e.dial(context.Background(), "direct", tg.Listener.Addr().String()); err == nil {
		t.Fatal("dialled after Stop")
	}
}

type deadlineOutbound struct{ has chan bool }

func (d deadlineOutbound) Dial(ctx context.Context, _ string) (net.Conn, error) {
	_, ok := ctx.Deadline()
	d.has <- ok
	return nil, io.EOF
}
func (d deadlineOutbound) Close() error { return nil }

func TestDownloadsDialWithATimeout(t *testing.T) {
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "s5", Kind: KindSOCKS5, Host: "127.0.0.1", Port: 1})
	x, _ := startEngine(t, cfg, nil)
	o := deadlineOutbound{make(chan bool, 4)}
	x.e.mu.Lock()
	x.e.outbounds["s5"] = o
	x.e.mu.Unlock()
	x.Download("d", "s5", "http://a.test/", "", filepath.Join(t.TempDir(), "f"), nil)
	if !<-o.has {
		t.Fatal("a server that never answers would hang the download and every tab behind it")
	}
}

func TestDownloadClosesItsConnection(t *testing.T) {
	closed := make(chan struct{}, 1)
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "file") }))
	srv.Config.ConnState = func(_ net.Conn, s http.ConnState) {
		if s == http.StateClosed {
			select {
			case closed <- struct{}{}:
			default:
			}
		}
	}
	srv.Start()
	defer srv.Close()
	x, _ := startEngine(t, baseConfig(), nil)
	if err := x.Download("d", "direct", srv.URL, "", filepath.Join(t.TempDir(), "f"), nil); err != nil {
		t.Fatal(err)
	}
	select {
	case <-closed:
	case <-time.After(3 * time.Second):
		t.Fatal("the connection stayed open")
	}
}

func TestDownloadKeepsCookiesOffPlainHTTP(t *testing.T) {
	var got atomic.Value
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got.Store(r.Header.Get("Cookie")) }))
	defer plain.Close()
	cert, roots := testCert(t, "127.0.0.1")
	secure := httptest.NewUnstartedServer(http.RedirectHandler(plain.URL, http.StatusFound))
	secure.TLS = tlsWith(cert)
	secure.StartTLS()
	defer secure.Close()
	x, _ := startEngine(t, baseConfig(), roots)
	if err := x.Download("d", "direct", secure.URL, `{"Cookie":"session=1"}`, filepath.Join(t.TempDir(), "f"), nil); err != nil {
		t.Fatal(err)
	}
	if got.Load() != "" {
		t.Fatalf("cookie sent unencrypted: %q", got.Load())
	}
}

func TestSSHSessionSurvivesUnrelatedUpdate(t *testing.T) {
	tg := newTarget(t)
	sshPort, fp, logins := sshServer(t, nil)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: fp})
	x, port := startEngine(t, cfg, nil)
	c := openTunnel(t, port, "ssh", tg.Listener.Addr().String())
	cfg.Profiles[1].Name = "Renamed"
	apply(t, x, cfg)
	io.WriteString(c, "GET /still HTTP/1.1\r\nHost: x\r\n\r\n")
	if _, err := http.ReadResponse(bufio.NewReader(c), nil); err != nil {
		t.Fatalf("an unrelated change closed the SSH session: %v", err)
	}
	// Another trusted key is a different server: the old session must go.
	cfg.Profiles[1].SSHHostKey = "SHA256:other"
	apply(t, x, cfg)
	if _, err := viaSOCKS(t, port, "ssh", testToken, tg.URL); err == nil || logins.Load() != 1 {
		t.Fatalf("the old session was used after its key changed (%v)", err)
	}
}

func TestPrivateDNSNeverUsesAnotherServer(t *testing.T) {
	var other atomic.Int64
	elsewhere := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { other.Add(1) }))
	defer elsewhere.Close()
	cert, roots := testCert(t, "dns.test")
	srv := httptest.NewUnstartedServer(http.RedirectHandler(elsewhere.URL, http.StatusTemporaryRedirect))
	srv.TLS = tlsWith(cert)
	srv.StartTLS()
	defer srv.Close()
	_, p, _ := net.SplitHostPort(srv.Listener.Addr().String())
	r, err := newDoHResolver("https://dns.test:"+p+"/", nil, roots)
	if err != nil {
		t.Fatal(err)
	}
	// Reach the test server by name without any DNS, wherever a redirect points.
	r.client.Transport.(*http.Transport).DialContext = func(ctx context.Context, n, addr string) (net.Conn, error) {
		if strings.HasPrefix(addr, "dns.test:") {
			addr = srv.Listener.Addr().String()
		}
		return new(net.Dialer).DialContext(ctx, n, addr)
	}
	if _, err := r.LookupIP(context.Background(), "secret-site.test"); err == nil {
		t.Fatal("a redirect counted as an answer")
	}
	if other.Load() != 0 {
		t.Fatal("the lookup followed a redirect to another server, unencrypted")
	}

	if _, err := newDoHResolver("https://dns.test/", []string{"dns.test"}, nil); err == nil {
		t.Fatal("bad server addresses fell back to the system's DNS")
	}
}

// frozenRelay passes connections on to addr; freeze silences the open ones,
// as when a phone leaves its Wi-Fi.
func frozenRelay(t *testing.T, addr string) (port string, freeze func()) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	var frozen atomic.Int64
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			up, err := net.Dial("tcp", addr)
			if err != nil {
				c.Close()
				continue
			}
			t.Cleanup(func() { c.Close(); up.Close() })
			born := frozen.Load()
			relay := func(to, from net.Conn) {
				b := make([]byte, 16<<10)
				for {
					n, err := from.Read(b)
					if err != nil {
						return
					}
					if frozen.Load() == born {
						to.Write(b[:n])
					}
				}
			}
			go relay(up, c)
			go relay(c, up)
		}
	}()
	_, port, _ = net.SplitHostPort(l.Addr().String())
	return port, func() { frozen.Add(1) }
}

func TestPrivateDNSRecoversFromNetworkChange(t *testing.T) {
	var queries atomic.Int64
	dohPort, roots := dohServer(t, &queries)
	port, freeze := frozenRelay(t, "127.0.0.1:"+dohPort)
	r, err := newDoHResolver("https://dns.test:"+port+"/", []string{"127.0.0.1"}, roots)
	if err != nil {
		t.Fatal(err)
	}
	r.client.Timeout = time.Second
	lookup := func() error {
		r.mu.Lock()
		r.cache = map[string]cacheEntry{}
		r.mu.Unlock()
		_, err := r.LookupIP(context.Background(), "site.test")
		return err
	}
	if err := lookup(); err != nil {
		t.Fatal(err)
	}
	freeze()
	if lookup() == nil {
		t.Fatal("answered over a frozen connection")
	}
	if err := lookup(); err != nil {
		t.Fatalf("still on the dead connection: %v", err)
	}
}

type countingResolver struct{ asked atomic.Int64 }

func (r *countingResolver) LookupIP(context.Context, string) ([]net.IP, error) {
	r.asked.Add(1)
	return nil, io.EOF
}

func TestOnionNamesAreNeverLookedUp(t *testing.T) {
	r := &countingResolver{}
	d := newDirectDialer(r, false)
	for _, h := range []string{"abc.onion:80", "www.ABC.Onion.:443"} {
		if _, err := d.Dial(context.Background(), h); err == nil {
			t.Fatal("dialled an onion name")
		}
	}
	if r.asked.Load() != 0 {
		t.Fatal("DNS was asked for an onion name")
	}
	d.Dial(context.Background(), "myonion:80")
	if r.asked.Load() != 1 {
		t.Fatal("an ordinary name wasn't looked up")
	}
}

func TestDirectProfileCantHideAServer(t *testing.T) {
	cfg := baseConfig()
	cfg.Profiles[0] = Profile{ID: "direct", Kind: KindSOCKS5, Host: "127.0.0.1", Port: 1080}
	if cfg.Validate() == nil {
		t.Fatal("accepted, but its traffic would go straight out")
	}
}

func TestBadTargetsAreRefused(t *testing.T) {
	for _, a := range []string{"a.test", ":80", "a.test:", "a.test:0", "a.test:65616", "a.test:http", "a\r\nX: y:80", "a b:80", strings.Repeat("a", 256) + ":80"} {
		if _, err := checkTarget(a); err == nil {
			t.Errorf("%q accepted", a)
		}
	}
	for _, a := range []string{"a.test:80", "[2001:db8::1]:443", "1.2.3.4:65535"} {
		if _, err := checkTarget(a); err != nil {
			t.Errorf("%q: %v", a, err)
		}
	}
}

func TestPlainHTTPAnswerWithoutLength(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		http.ReadRequest(bufio.NewReader(c))
		io.WriteString(c, "HTTP/1.1 200 OK\r\n\r\nall of it")
		c.Close()
	}()
	_, port := startEngine(t, baseConfig(), nil)
	c, _ := dialEngine(t, port)
	c.SetDeadline(time.Now().Add(3 * time.Second))
	io.WriteString(c, "GET http://"+l.Addr().String()+"/ HTTP/1.1\r\nHost: x\r\n"+proxyAuthHeader("direct")+"\r\n")
	b, err := io.ReadAll(c)
	if err != nil || !strings.HasSuffix(string(b), "all of it") {
		t.Fatalf("the page never finishes loading: %q %v", b, err)
	}
}

func TestSlowUploadOutlastsSignInTimeout(t *testing.T) {
	old := handshakeTimeout
	handshakeTimeout = 300 * time.Millisecond
	defer func() { handshakeTimeout = old }()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, err := io.ReadAll(r.Body)
		fmt.Fprint(w, len(b), err)
	}))
	defer srv.Close()
	x, port := startEngine(t, baseConfig(), nil)
	defer x.Stop() // before handshakeTimeout is put back
	c, br := dialEngine(t, port)
	io.WriteString(c, "POST "+srv.URL+" HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\n"+proxyAuthHeader("direct")+"\r\nabc")
	time.Sleep(600 * time.Millisecond)
	io.WriteString(c, "def")
	resp, err := http.ReadResponse(br, nil)
	if err != nil {
		t.Fatal(err)
	}
	if b, _ := io.ReadAll(resp.Body); string(b) != "6 <nil>" {
		t.Fatalf("got %q", b)
	}
}

func TestLeavingWebViewEndsPlainHTTPRequest(t *testing.T) {
	started, ended := make(chan struct{}), make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.(http.Flusher).Flush()
		close(started)
		<-r.Context().Done()
		close(ended)
	}))
	defer srv.Close()
	_, port := startEngine(t, baseConfig(), nil)
	c, br := dialEngine(t, port)
	io.WriteString(c, "GET "+srv.URL+" HTTP/1.1\r\nHost: x\r\n"+proxyAuthHeader("direct")+"\r\n")
	<-started
	if _, err := http.ReadResponse(br, nil); err != nil {
		t.Fatal(err)
	}
	c.Close()
	select {
	case <-ended:
	case <-time.After(3 * time.Second):
		t.Error("the connection to the site stayed open after the tab closed")
		srv.CloseClientConnections()
	}
}

func TestCancelledDialDoesntPanic(t *testing.T) {
	for i := 0; i < 200; i++ {
		ctx, cancel := context.WithCancel(context.Background())
		via := func(context.Context, string) (net.Conn, error) {
			a, b := net.Pipe()
			t.Cleanup(func() { a.Close(); b.Close() })
			cancel()
			return a, nil
		}
		o, err := newVLESSOutbound(&Profile{Host: "a.test", Port: 1, VLESS: &VLESSConfig{UUID: testUUID}}, via, nil)
		if err != nil {
			t.Fatal(err)
		}
		if c, err := o.Dial(ctx, "b.test:80"); err == nil {
			c.Close()
		}
	}
}

func TestBadVLESSHostDoesntPanic(t *testing.T) {
	via := func(context.Context, string) (net.Conn, error) {
		a, b := net.Pipe()
		go io.Copy(io.Discard, b)
		t.Cleanup(func() { a.Close(); b.Close() })
		return a, nil
	}
	for _, network := range []string{"ws", "httpupgrade", "grpc", "xhttp"} {
		link := "vless://" + testUUID + "@a.test:443?type=" + network + "&host=bad%20host%7F"
		p, err := parseLink(link)
		if err != nil {
			t.Fatal(err)
		}
		o, err := newVLESSOutbound(p, via, nil)
		if err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		if _, err := o.Dial(ctx, "b.test:80"); err == nil {
			t.Errorf("%s: a bad host was accepted", network)
		}
		cancel()
	}
}

func TestHugeGRPCMessageIsRefused(t *testing.T) {
	g := &grpcReader{r: bufio.NewReader(strings.NewReader("\x00\xff\xff\xff\xffx"))}
	if _, err := g.Read(make([]byte, 10)); err == nil || err == io.ErrUnexpectedEOF {
		t.Fatalf("4 GB were set aside for a bad answer: %v", err)
	}
}

func TestRandomFingerprintAlwaysWorksWithReality(t *testing.T) {
	port, pub := realityServer(t, visionFlow)
	via := func(ctx context.Context, a string) (net.Conn, error) {
		return new(net.Dialer).DialContext(ctx, "tcp", a)
	}
	for _, fp := range []string{"random", "chrome", "firefox", "safari", "ios", "edge"} {
		n := 1
		if fp == "random" { // a new hello each time
			n = 100
		}
		o, err := newVLESSOutbound(&Profile{Host: "127.0.0.1", Port: port, VLESS: &VLESSConfig{
			UUID: testUUID, Flow: visionFlow, Security: "reality", SNI: "reality.test", PublicKey: pub, Fingerprint: fp}}, via, nil)
		if err != nil {
			t.Fatal(err)
		}
		for i := 0; i < n; i++ {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			c, err := o.Dial(ctx, "b.test:80")
			cancel()
			if err != nil {
				t.Fatalf("%s, try %d: %v", fp, i, err)
			}
			c.Close()
		}
	}
}

func TestErrorsDontRepeatPasswords(t *testing.T) {
	for _, l := range []string{
		"socks5://user:hunter2%zz@host:1080",
		"socks5://user:hunter2@host:10 80",
		"socks5://host:hunter2",
		"http://user:hunter2@ho st:1",
		"user:pass:1.2.3.4:hunter2:x",
		"user:hunter2",
		"a:b:c:hunter2",
		"1.2.3.4:hunter2:user:pass",
		"vless://hunter2@host",
	} {
		_, err := ParseLink(l)
		if err == nil {
			t.Errorf("%s was accepted", l)
		} else if strings.Contains(err.Error(), "hunter2") {
			t.Errorf("the error repeats the password: %v", err)
		}
	}
}

func TestBlankBridgeLineIsAnError(t *testing.T) {
	if _, err := TorrcOptions("", `["  "]`, ""); err == nil {
		t.Fatal("accepted; Tor would start without a bridge")
	}
}

func TestWebshareKeyStaysWithWebshare(t *testing.T) {
	var stolen atomic.Int64
	other := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) { stolen.Add(1) }))
	defer other.Close()
	var pages atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		pages.Add(1)
		next := "null"
		if r.URL.Query().Get("page") == "1" {
			next = `"` + other.URL + `/list/?mode=direct&page=2"`
		}
		fmt.Fprintf(w, `{"next":%s,"results":[{"username":"u","password":"p","proxy_address":"1.2.3.4","port":80,"valid":true}]}`, next)
	}))
	defer srv.Close()
	old := webshareAPI
	webshareAPI = srv.URL
	defer func() { webshareAPI = old }()
	list, err := webshareProxies(context.Background(), "key")
	if err != nil || len(list) != 2 || pages.Load() != 2 {
		t.Fatalf("%d proxies from %d pages, %v", len(list), pages.Load(), err)
	}
	if stolen.Load() != 0 {
		t.Fatal("the API key was sent to another server")
	}
}

// One server that isn't filled in yet mustn't keep the engine on its old
// config, and mustn't let its own tabs out directly either.
func TestIncompleteProfileFailsAlone(t *testing.T) {
	tg := newTarget(t)
	socks := newFakeSocks(t)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "p1", Kind: KindSOCKS5, Host: "127.0.0.1", Port: socks.port()})
	x, port := startEngine(t, cfg, nil)

	pj, err := ParseLink("ssh://user@example.com") // no password yet
	if err != nil {
		t.Fatal(err)
	}
	var pasted Profile
	json.Unmarshal([]byte(pj), &pasted)
	pasted.ID = "pasted"
	broken := map[string]Profile{
		"pasted": pasted,
		"nohost": {ID: "nohost", Kind: KindSOCKS5},
		"novpn":  {ID: "novpn", Kind: KindVLESS, Host: "a.test", Port: 443},
		"nokind": {ID: "nokind"},
		"future": {ID: "future", Kind: "warp", Host: "a.test", Port: 1},
	}
	for _, p := range broken {
		cfg.Profiles = append(cfg.Profiles, p)
	}
	cfg.AppProfile = "p1"
	cfg.Aliases = map[string]string{"group": "pasted"}
	cfg.Rules = []Rule{{Site: "ruled.test", ProfileID: "pasted"}}
	b, _ := json.Marshal(cfg)
	if _, err := x.Start(string(b)); err != nil {
		t.Fatalf("the whole config was refused: %v", err)
	}
	if ValidateConfig(string(b)) == "" {
		t.Error("ValidateConfig doesn't mention the incomplete server")
	}
	if _, err := viaSOCKS(t, port, AppUser, testToken, tg.URL); err != nil || len(socks.seen()) != 1 {
		t.Fatalf("the rest of the config isn't in use: %v, proxy saw %v", err, socks.seen())
	}

	hits := tg.hits.Load()
	users := []string{"group"}
	for id := range broken {
		users = append(users, id)
	}
	for _, id := range users {
		if _, err := viaSOCKS(t, port, id, testToken, tg.URL); err == nil {
			t.Errorf("%s: socks request worked", id)
		}
		if _, err := viaHTTP(t, port, id, testToken, tg.URL, nil); err == nil {
			t.Errorf("%s: http request worked", id)
		}
	}
	if _, err := viaSOCKS(t, port, "direct", testToken, "http://ruled.test:"+tg.port()); err == nil {
		t.Error("a site ruled to the incomplete server loaded")
	}
	if tg.hits.Load() != hits {
		t.Fatal("an incomplete server's traffic went out another way")
	}
	if s := x.TestProfile("pasted", 1000); !strings.Contains(s, "SSH needs a password or a key") {
		t.Errorf("unclear error: %s", s)
	}

	for _, bad := range []string{"", "{", `{"token":"` + testToken + `","profiles":[{"id":"a","kind":"socks5","port":"x"}]}`} {
		if _, err := x.Start(bad); err == nil {
			t.Errorf("accepted %q", bad)
		}
	}
}

// WebSocket and HTTPUpgrade speak HTTP/1.1, gRPC and XHTTP speak HTTP/2, and
// the hello must say so, whatever the copied browser or the link offers.
func TestHelloOffersWhatTheTransportSpeaks(t *testing.T) {
	cert, roots := testCert(t, "vless.test")
	offered := make(chan []string, 1)
	l, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert},
		GetConfigForClient: func(h *tls.ClientHelloInfo) (*tls.Config, error) {
			offered <- h.SupportedProtos
			return nil, nil
		}})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() { c.(*tls.Conn).Handshake(); c.Close() }()
		}
	}()
	via := func(ctx context.Context, a string) (net.Conn, error) {
		return new(net.Dialer).DialContext(ctx, "tcp", a)
	}
	for _, fp := range []string{"chrome", "firefox", "safari", "ios", "edge", "random"} {
		for _, c := range []struct{ network, link, want string }{
			{"ws", "", "http/1.1"},
			{"ws", "h2,http/1.1", "http/1.1"},
			{"httpupgrade", "", "http/1.1"},
			{"grpc", "", "h2"},
			{"xhttp", "h3,h2", "h2"},
			{"tcp", "", "h2,http/1.1"},
			{"tcp", "http/1.1", "http/1.1"},
			{"tcp", "h3", "h2,http/1.1"},
		} {
			o, err := newVLESSOutbound(&Profile{Host: "127.0.0.1", Port: l.Addr().(*net.TCPAddr).Port, VLESS: &VLESSConfig{
				UUID: testUUID, Network: c.network, Security: "tls", SNI: "vless.test", Fingerprint: fp, ALPN: c.link}}, via, roots)
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			if conn, err := o.Dial(ctx, "b.test:80"); err == nil {
				conn.Close()
			}
			cancel()
			select {
			case got := <-offered:
				if strings.Join(got, ",") != c.want {
					t.Errorf("%s over %s, link alpn %q: offered %v, want %s", fp, c.network, c.link, got, c.want)
				}
			case <-time.After(5 * time.Second):
				t.Fatalf("%s over %s: no hello", fp, c.network)
			}
		}
	}
}

func TestLongHeadersAreRefusedBeforeSignIn(t *testing.T) {
	tg := newTarget(t)
	_, port := startEngine(t, baseConfig(), nil)
	c, br := dialEngine(t, port)
	go func() {
		io.WriteString(c, "GET http://a.test/ HTTP/1.1\r\nX: ")
		chunk := []byte(strings.Repeat("a", 64<<10))
		for i := 0; i < 160; i++ { // 10 MB
			if _, err := c.Write(chunk); err != nil {
				return
			}
		}
		t.Error("the engine read 10 MB of headers from someone who didn't sign in")
	}()
	// The answer may be lost, as data is still on its way when the engine hangs up.
	if resp, err := http.ReadResponse(br, nil); err == nil && resp.StatusCode != http.StatusRequestHeaderFieldsTooLarge {
		t.Errorf("answered %s", resp.Status)
	}
	c.Close()

	// Large but ordinary cookies are fine, on every request of a connection.
	c, br = dialEngine(t, port)
	cookie := "Cookie: " + strings.Repeat("c", 40<<10) + "\r\n"
	for i := 0; i < 3; i++ {
		io.WriteString(c, "GET "+tg.URL+"/ok HTTP/1.1\r\nHost: x\r\n"+cookie+proxyAuthHeader("direct")+"\r\n")
		resp, err := http.ReadResponse(br, nil)
		if err != nil {
			t.Fatal(err)
		}
		if b, _ := io.ReadAll(resp.Body); string(b) != "hello /ok" {
			t.Fatalf("request %d: %s %q", i, resp.Status, b)
		}
	}
	// So is a body far over the limit.
	c, br = dialEngine(t, port)
	io.WriteString(c, "POST "+tg.URL+"/big HTTP/1.1\r\nHost: x\r\nContent-Length: 200000\r\n"+proxyAuthHeader("direct")+"\r\n"+strings.Repeat("b", 200000))
	if resp, err := http.ReadResponse(br, nil); err != nil || resp.StatusCode != 200 {
		t.Fatalf("big body: %v %v", resp, err)
	}
}

// A site may answer before it has read the whole body. What's left of the
// body must not be taken for another request.
func TestEarlyAnswerEndsConnection(t *testing.T) {
	tg := newTarget(t)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		c, err := l.Accept()
		if err != nil {
			return
		}
		http.ReadRequest(bufio.NewReader(c))
		io.WriteString(c, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
		io.Copy(io.Discard, c)
	}()
	_, port := startEngine(t, baseConfig(), nil)
	c, br := dialEngine(t, port)
	hidden := "GET " + tg.URL + "/hidden HTTP/1.1\r\nHost: x\r\n" + proxyAuthHeader("direct") + "\r\n"
	io.WriteString(c, "POST http://"+l.Addr().String()+"/ HTTP/1.1\r\nHost: x\r\nContent-Length: "+
		strconv.Itoa(10+len(hidden))+"\r\n"+proxyAuthHeader("direct")+"\r\n0123456789")
	if resp, err := http.ReadResponse(br, nil); err != nil || resp.StatusCode != 403 || !resp.Close {
		t.Fatalf("%+v %v", resp, err)
	}
	io.WriteString(c, hidden)
	io.Copy(io.Discard, br)
	if tg.hits.Load() != 0 {
		t.Fatal("part of a body was sent as a request")
	}
}

// deafListener is a listening port the system took away: Accept waits or
// fails, and nothing connects.
type deafListener struct {
	addr   net.Addr
	err    error
	closed chan struct{}
	once   sync.Once
}

func (l *deafListener) Accept() (net.Conn, error) {
	if l.err != nil {
		return nil, l.err
	}
	<-l.closed
	return nil, net.ErrClosed
}
func (l *deafListener) Close() error   { l.once.Do(func() { close(l.closed) }); return nil }
func (l *deafListener) Addr() net.Addr { return l.addr }

func startWithListener(t *testing.T, cfg *Config, l net.Listener) *Engine {
	t.Helper()
	x := NewEngine()
	e, err := newEngine(cfg, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	e.serve(l)
	x.e = e
	t.Cleanup(x.Stop)
	return x
}

func TestStartRevivesDeadPort(t *testing.T) {
	tg := newTarget(t)
	cfg := baseConfig()
	b, _ := json.Marshal(cfg)
	addr := func() *net.TCPAddr { return &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: closedPort(t)} }

	t.Run("silent", func(t *testing.T) {
		dead := &deafListener{addr: addr(), closed: make(chan struct{})}
		x := startWithListener(t, cfg, dead)
		port, err := x.Start(string(b))
		if err != nil || port != dead.addr.(*net.TCPAddr).Port || port != x.Port() {
			t.Fatalf("port %d, %v; want the same port again", port, err)
		}
		if body, err := viaSOCKS(t, port, "direct", testToken, tg.URL+"/x"); err != nil || body != "hello /x" {
			t.Fatalf("%q %v", body, err)
		}
	})
	t.Run("taken by another app", func(t *testing.T) {
		other, _ := silentServer(t)
		dead := &deafListener{addr: &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: other}, closed: make(chan struct{})}
		x := startWithListener(t, cfg, dead)
		port, err := x.Start(string(b))
		if err != nil || port == other {
			t.Fatalf("port %d, %v: web views would hand their requests to another app", port, err)
		}
		if _, err := viaSOCKS(t, port, "direct", testToken, tg.URL); err != nil {
			t.Fatal(err)
		}
	})
	t.Run("failing", func(t *testing.T) {
		// Nobody calls Start; the engine notices by itself.
		dead := &deafListener{addr: addr(), err: syscall.EINVAL, closed: make(chan struct{})}
		x := startWithListener(t, cfg, dead)
		waitFor(t, "listening again", func() bool {
			_, err := viaSOCKS(t, dead.addr.(*net.TCPAddr).Port, "direct", testToken, tg.URL)
			return err == nil
		})
		quickly(t, "Stop", x.Stop)
	})
	t.Run("too many open files", func(t *testing.T) {
		dead := &deafListener{addr: addr(), err: syscall.EMFILE, closed: make(chan struct{})}
		x := startWithListener(t, cfg, dead)
		time.Sleep(300 * time.Millisecond)
		if x.e.currentListener() != net.Listener(dead) {
			t.Error("a passing shortage closed the port")
		}
		quickly(t, "Stop", x.Stop)
	})
}

func TestTurningTorOffClosesItsConnections(t *testing.T) {
	tg := newTarget(t)
	cfg := baseConfig()
	cfg.TorSocksPort = newFakeSocks(t).port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor})
	x, port := startEngine(t, cfg, nil)
	addr := tg.Listener.Addr().String()
	direct, through := openTunnel(t, port, "direct", addr), openTunnel(t, port, "tor", addr)
	cfg.TorSocksPort = 0
	apply(t, x, cfg)
	through.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := through.Read(make([]byte, 1)); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("a connection over Tor stayed open: %v", err)
	}
	direct.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
	if _, err := direct.Read(make([]byte, 1)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("another profile's connection was closed: %v", err)
	}
}

func TestClosingOneProfilesConnections(t *testing.T) {
	tg := newTarget(t)
	cfg := baseConfig()
	sshPort, fp, _ := sshServer(t, nil)
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: fp})
	x, port := startEngine(t, cfg, nil)
	addr := tg.Listener.Addr().String()
	direct, through := openTunnel(t, port, "direct", addr), openTunnel(t, port, "ssh", addr)
	x.CloseProfileConnections("ssh")
	x.CloseProfileConnections("nobody")
	through.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := through.Read(make([]byte, 1)); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("the profile's connection stayed open: %v", err)
	}
	direct.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
	if _, err := direct.Read(make([]byte, 1)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("another profile's connection was closed: %v", err)
	}
	openTunnel(t, port, "ssh", addr)
}

// An onion site can take Tor over 25 seconds to find, so Tor gets longer.
func TestTorGetsLongerToConnect(t *testing.T) {
	cfg := baseConfig()
	cfg.AppProfile = "tor"
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor})
	cfg.Rules = append(cfg.Rules, Rule{Site: "ruled.test", ProfileID: "tor"})
	x, _ := startEngine(t, cfg, nil)
	for _, c := range []struct {
		user, host string
		want       time.Duration
	}{
		{"tor", "site.test", torDialTimeout},
		{AppUser, "site.test", torDialTimeout},
		{"direct", "ruled.test", torDialTimeout},
		{"direct", "site.test", dialTimeout},
		{"nobody", "site.test", dialTimeout},
	} {
		if got := x.e.patience(c.user, c.host); got != c.want {
			t.Errorf("%s to %s: %v, want %v", c.user, c.host, got, c.want)
		}
	}
}

func TestApplyingTheSameConfigIsHarmless(t *testing.T) {
	tg := newTarget(t)
	var queries atomic.Int64
	dohPort, roots := dohServer(t, &queries)
	sshPort, fp, logins := sshServer(t, nil)
	cfg := baseConfig()
	cfg.DNS = DNSConfig{Mode: "doh", URL: "https://dns.test:" + dohPort + "/dns-query", Bootstrap: []string{"127.0.0.1"}}
	cfg.Aliases = map[string]string{"group": "direct"}
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: fp})
	x, port := startEngine(t, cfg, roots)
	addr := tg.Listener.Addr().String()
	open := []net.Conn{openTunnel(t, port, "group", addr), openTunnel(t, port, "ssh", addr)}
	page := "http://site.test:" + tg.port() + "/"
	if _, err := viaSOCKS(t, port, "direct", testToken, page); err != nil {
		t.Fatal(err)
	}
	asked := queries.Load()

	b, _ := json.Marshal(cfg)
	l := x.e.currentListener()
	start := time.Now()
	const n = 100
	for i := 0; i < n; i++ {
		if p, err := x.Start(string(b)); err != nil || p != port {
			t.Fatalf("port %d, %v", p, err)
		}
		if err := x.Update(string(b)); err != nil {
			t.Fatal(err)
		}
	}
	each := time.Since(start) / n
	t.Logf("%v for each Start and Update", each)
	if each > 20*time.Millisecond {
		t.Errorf("%v for each Start and Update", each)
	}
	if x.e.currentListener() != l {
		t.Error("a healthy listener was replaced")
	}
	for _, c := range open {
		io.WriteString(c, "GET /still HTTP/1.1\r\nHost: x\r\n\r\n")
		if _, err := http.ReadResponse(bufio.NewReader(c), nil); err != nil {
			t.Errorf("an open connection was dropped: %v", err)
		}
	}
	if _, err := viaSOCKS(t, port, "direct", testToken, page); err != nil {
		t.Fatal(err)
	}
	if queries.Load() != asked || logins.Load() != 1 {
		t.Errorf("%d more DNS lookups, %d SSH sign-ins", queries.Load()-asked, logins.Load())
	}
}

// A connection that was still being made has the old way out too.
func TestClosingAProfileWhileConnecting(t *testing.T) {
	tg := newTarget(t)
	cfg := baseConfig()
	sshPort, fp, _ := sshServer(t, nil)
	// Holds the SSH connection back until the profile was closed.
	gate, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer gate.Close()
	connecting, closed := make(chan struct{}), make(chan struct{})
	go func() {
		c, err := gate.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		close(connecting)
		<-closed
		server, err := net.Dial("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(sshPort)))
		if err != nil {
			return
		}
		defer server.Close()
		go io.Copy(server, c)
		io.Copy(c, server)
	}()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: gate.Addr().(*net.TCPAddr).Port, Username: "alice", Password: "secret", SSHHostKey: fp})
	x, port := startEngine(t, cfg, nil)
	go func() {
		<-connecting
		x.CloseProfileConnections("ssh")
		close(closed)
	}()
	addr := tg.Listener.Addr().String()
	early := openTunnel(t, port, "ssh", addr)
	early.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, err := early.Read(make([]byte, 1)); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("the connection being made stayed open: %v", err)
	}
	later := openTunnel(t, port, "ssh", addr)
	later.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
	if _, err := later.Read(make([]byte, 1)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Errorf("a connection made afterwards was closed: %v", err)
	}
}
