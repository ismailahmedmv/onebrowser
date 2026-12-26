package onecore

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"

	"golang.org/x/net/dns/dnsmessage"
)

func TestDirectThroughSOCKSAndHTTP(t *testing.T) {
	tg := newTarget(t)
	_, port := startEngine(t, baseConfig(), nil)

	body, err := viaSOCKS(t, port, "direct", testToken, tg.URL+"/socks")
	if err != nil || body != "hello /socks" {
		t.Fatalf("socks: %q %v", body, err)
	}
	body, err = viaHTTP(t, port, "direct", testToken, tg.URL+"/plain", nil)
	if err != nil || body != "hello /plain" {
		t.Fatalf("http forward: %q %v", body, err)
	}

	// HTTPS through CONNECT.
	cert, roots := testCert(t, "127.0.0.1")
	secure := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "secure")
	}))
	secure.TLS = &tls.Config{Certificates: []tls.Certificate{cert}}
	secure.StartTLS()
	defer secure.Close()
	body, err = viaHTTP(t, port, "direct", testToken, secure.URL, roots)
	if err != nil || body != "secure" {
		t.Fatalf("connect: %q %v", body, err)
	}
}

func TestProxyNeedsTokenAndKnownProfile(t *testing.T) {
	tg := newTarget(t)
	_, port := startEngine(t, baseConfig(), nil)

	if _, err := viaHTTP(t, port, "", "", tg.URL, nil); err == nil || !strings.Contains(err.Error(), "407") {
		t.Fatalf("no credentials: want 407, got %v", err)
	}
	if _, err := viaHTTP(t, port, "direct", "wrong-token-wrong-token", tg.URL, nil); err == nil || !strings.Contains(err.Error(), "407") {
		t.Fatalf("wrong token: want 407, got %v", err)
	}
	if _, err := viaHTTP(t, port, "nope", testToken, tg.URL, nil); err == nil {
		t.Fatal("unknown profile was let through")
	}
	if _, err := viaSOCKS(t, port, "direct", "wrong-token-wrong-token", tg.URL); err == nil {
		t.Fatal("socks with wrong token was let through")
	}
	// No sign-in method at all.
	c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.Write([]byte{5, 1, 0})
	reply := make([]byte, 2)
	io.ReadFull(c, reply)
	if reply[1] != 0xff {
		t.Fatalf("socks without sign-in: want 0xff, got %x", reply[1])
	}
	if tg.hits.Load() != 0 {
		t.Fatalf("target was reached %d times without a valid sign-in", tg.hits.Load())
	}
}

func TestHTTPProxyAnswersChallengeOnSameConnection(t *testing.T) {
	// Android's WebView sends the request, gets 407, then asks again with the
	// credentials from onReceivedHttpAuthRequest.
	tg := newTarget(t)
	_, port := startEngine(t, baseConfig(), nil)
	c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	addr := tg.Listener.Addr().String()
	io.WriteString(c, "CONNECT "+addr+" HTTP/1.1\r\nHost: "+addr+"\r\n\r\n")
	buf := make([]byte, 4096)
	n, _ := c.Read(buf)
	if !strings.Contains(string(buf[:n]), "407") || !strings.Contains(string(buf[:n]), "Proxy-Authenticate: Basic") {
		t.Fatalf("first reply: %q", buf[:n])
	}
	auth := "ZGlyZWN0OnRlc3QtdG9rZW4tMDEyMzQ1Njc4OWFiY2RlZg==" // direct:test-token-0123456789abcdef
	io.WriteString(c, "CONNECT "+addr+" HTTP/1.1\r\nHost: "+addr+"\r\nProxy-Authorization: Basic "+auth+"\r\n\r\n")
	n, _ = c.Read(buf)
	if !strings.HasPrefix(string(buf[:n]), "HTTP/1.1 200") {
		t.Fatalf("second reply: %q", buf[:n])
	}
	io.WriteString(c, "GET /again HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	all, _ := io.ReadAll(c)
	if !strings.Contains(string(all), "hello /again") {
		t.Fatalf("tunnel reply: %q", all)
	}
}

func TestChainThroughUpstreamSOCKS5AndHTTP(t *testing.T) {
	tg := newTarget(t)
	// Engine B plays the user's own proxy server.
	_, upPort := startEngine(t, baseConfig(), nil)

	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "s5", Kind: KindSOCKS5, Host: "127.0.0.1", Port: upPort, Username: "direct", Password: testToken},
		Profile{ID: "h", Kind: KindHTTP, Host: "127.0.0.1", Port: upPort, Username: "direct", Password: testToken},
		Profile{ID: "badpass", Kind: KindSOCKS5, Host: "127.0.0.1", Port: upPort, Username: "direct", Password: "wrong-wrong-wrong-wrong"},
	)
	_, port := startEngine(t, cfg, nil)
	for _, id := range []string{"s5", "h"} {
		body, err := viaSOCKS(t, port, id, testToken, tg.URL+"/"+id)
		if err != nil || body != "hello /"+id {
			t.Fatalf("%s over socks: %q %v", id, body, err)
		}
		body, err = viaHTTP(t, port, id, testToken, tg.URL+"/"+id+"h", nil)
		if err != nil || body != "hello /"+id+"h" {
			t.Fatalf("%s over http: %q %v", id, body, err)
		}
	}
	if _, err := viaSOCKS(t, port, "badpass", testToken, tg.URL); err == nil {
		t.Fatal("upstream with a wrong password worked")
	}
}

func TestHTTPSProxy(t *testing.T) {
	tg := newTarget(t)
	_, upPort := startEngine(t, baseConfig(), nil)
	// A TLS front for engine B makes it an HTTPS proxy, like NordVPN's port 89.
	cert, roots := testCert(t, "proxy.test")
	l, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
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
			go func() {
				defer c.Close()
				up, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(upPort))
				if err != nil {
					return
				}
				defer up.Close()
				go io.Copy(up, c)
				io.Copy(c, up)
			}()
		}
	}()
	tlsPort := l.Addr().(*net.TCPAddr).Port
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "tls", Kind: KindHTTPS, Host: "127.0.0.1", SNI: "proxy.test", Port: tlsPort, Username: "direct", Password: testToken},
		Profile{ID: "tlsbadname", Kind: KindHTTPS, Host: "127.0.0.1", SNI: "other.test", Port: tlsPort, Username: "direct", Password: testToken},
	)
	_, port := startEngine(t, cfg, roots)
	body, err := viaSOCKS(t, port, "tls", testToken, tg.URL+"/tls")
	if err != nil || body != "hello /tls" {
		t.Fatalf("https proxy: %q %v", body, err)
	}
	if _, err := viaSOCKS(t, port, "tlsbadname", testToken, tg.URL); err == nil {
		t.Fatal("https proxy with the wrong certificate name worked")
	}
}

func TestNoLeakWhenServerIsDown(t *testing.T) {
	tg := newTarget(t)
	dead := closedPort(t)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "down", Kind: KindSOCKS5, Host: "127.0.0.1", Port: dead},
		Profile{ID: "downssh", Kind: KindSSH, Host: "127.0.0.1", Port: dead, Username: "u", Password: "p"},
		Profile{ID: "tor", Kind: KindTor},
	)
	_, port := startEngine(t, cfg, nil)
	for _, id := range []string{"down", "downssh", "tor"} {
		if _, err := viaSOCKS(t, port, id, testToken, tg.URL); err == nil {
			t.Fatalf("%s: request worked with the server down", id)
		}
		if _, err := viaHTTP(t, port, id, testToken, tg.URL, nil); err == nil {
			t.Fatalf("%s: http request worked with the server down", id)
		}
	}
	if tg.hits.Load() != 0 {
		t.Fatalf("traffic went straight out %d times", tg.hits.Load())
	}
}

func TestBypassAndRules(t *testing.T) {
	tg := newTarget(t)
	dead := closedPort(t)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "down", Kind: KindSOCKS5, Host: "127.0.0.1", Port: dead, Bypass: []string{"127.0.0.1"}},
		Profile{ID: "down2", Kind: KindSOCKS5, Host: "127.0.0.1", Port: dead},
	)
	cfg.Rules = []Rule{{Site: "localhost", ProfileID: "direct"}}
	_, port := startEngine(t, cfg, nil)
	if body, err := viaSOCKS(t, port, "down", testToken, tg.URL+"/bypass"); err != nil || body != "hello /bypass" {
		t.Fatalf("bypass: %q %v", body, err)
	}
	if body, err := viaHTTP(t, port, "down2", testToken, "http://localhost:"+tg.port()+"/rule", nil); err != nil || body != "hello /rule" {
		t.Fatalf("rule: %q %v", body, err)
	}
	if _, err := viaSOCKS(t, port, "down2", testToken, tg.URL); err == nil {
		t.Fatal("down2 without a rule worked")
	}
}

func TestThisDeviceIsOffLimits(t *testing.T) {
	tg := newTarget(t)
	cfg := baseConfig()
	cfg.AllowLoopback = false
	_, port := startEngine(t, cfg, nil)
	for _, u := range []string{tg.URL, "http://localhost:" + tg.port(), "http://[::1]:" + tg.port()} {
		if _, err := viaSOCKS(t, port, "direct", testToken, u); err == nil {
			t.Fatalf("%s reachable over socks", u)
		}
		if _, err := viaHTTP(t, port, "direct", testToken, u, nil); err == nil {
			t.Fatalf("%s reachable over http", u)
		}
	}
	if tg.hits.Load() != 0 {
		t.Fatal("loopback target was reached")
	}
}

func TestTorProfileUsesTorPortWithIsolation(t *testing.T) {
	tg := newTarget(t)
	tor := newFakeSocks(t)
	cfg := baseConfig()
	cfg.TorSocksPort = tor.port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor1", Kind: KindTor}, Profile{ID: "tor2", Kind: KindTor})
	_, port := startEngine(t, cfg, nil)
	for _, id := range []string{"tor1", "tor2"} {
		// The name is sent to Tor, not looked up here.
		body, err := viaSOCKS(t, port, id, testToken, "http://target.test:"+tg.port()+"/tor")
		if err != nil || body != "hello /tor" {
			t.Fatalf("%s: %q %v", id, body, err)
		}
	}
	seen := tor.seen()
	if len(seen) != 2 || seen[0] != "onebrowser-tor1" || seen[1] != "onebrowser-tor2" {
		t.Fatalf("tor user names: %v", seen)
	}
}

// dohServer answers A queries for site.test with 127.0.0.1.
func dohServer(t *testing.T, queries *atomic.Int64) (string, *x509.CertPool) {
	cert, roots := testCert(t, "dns.test")
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Content-Type") != "application/dns-message" {
			http.Error(w, "bad type", 415)
			return
		}
		queries.Add(1)
		body, _ := io.ReadAll(r.Body)
		var q dnsmessage.Message
		if err := q.Unpack(body); err != nil {
			http.Error(w, "bad", 400)
			return
		}
		resp := dnsmessage.Message{Header: dnsmessage.Header{ID: q.ID, Response: true, RCode: dnsmessage.RCodeSuccess}, Questions: q.Questions}
		qq := q.Questions[0]
		switch {
		case qq.Name.String() == "site.test." && qq.Type == dnsmessage.TypeA:
			resp.Answers = []dnsmessage.Resource{{
				Header: dnsmessage.ResourceHeader{Name: qq.Name, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET, TTL: 300},
				Body:   &dnsmessage.AResource{A: [4]byte{127, 0, 0, 1}},
			}}
		case qq.Name.String() == "site.test.":
		default:
			resp.RCode = dnsmessage.RCodeNameError
		}
		out, _ := resp.Pack()
		w.Header().Set("Content-Type", "application/dns-message")
		w.Write(out)
	}))
	srv.TLS = &tls.Config{Certificates: []tls.Certificate{cert}}
	srv.EnableHTTP2 = true // like the real services
	srv.StartTLS()
	t.Cleanup(srv.Close)
	_, port, _ := net.SplitHostPort(srv.Listener.Addr().String())
	return port, roots
}

func TestPrivateDNS(t *testing.T) {
	tg := newTarget(t)
	var queries atomic.Int64
	dohPort, roots := dohServer(t, &queries)
	cfg := baseConfig()
	cfg.DNS = DNSConfig{Mode: "doh", URL: "https://dns.test:" + dohPort + "/dns-query", Bootstrap: []string{"127.0.0.1"}}
	_, port := startEngine(t, cfg, roots)

	for i := 0; i < 3; i++ {
		body, err := viaSOCKS(t, port, "direct", testToken, "http://site.test:"+tg.port()+"/dns")
		if err != nil || body != "hello /dns" {
			t.Fatalf("lookup %d: %q %v", i, body, err)
		}
	}
	// One A and one AAAA query; then the cache answers.
	if n := queries.Load(); n != 2 {
		t.Fatalf("DoH queries: want 2, got %d", n)
	}
	if _, err := viaSOCKS(t, port, "direct", testToken, "http://missing.test:"+tg.port()); err == nil {
		t.Fatal("missing name resolved")
	}
}

func TestPrivateDNSRejectsWrongCertificate(t *testing.T) {
	var queries atomic.Int64
	dohPort, _ := dohServer(t, &queries)
	cfg := baseConfig()
	cfg.DNS = DNSConfig{Mode: "doh", URL: "https://dns.test:" + dohPort + "/dns-query", Bootstrap: []string{"127.0.0.1"}}
	_, port := startEngine(t, cfg, nil) // system roots don't trust the test cert
	if _, err := viaSOCKS(t, port, "direct", testToken, "http://site.test:1/"); err == nil {
		t.Fatal("DoH worked with an untrusted certificate")
	}
	if queries.Load() != 0 {
		t.Fatal("query reached a server with an untrusted certificate")
	}
}

func TestUpdateKeepsPortAndChangesRoutes(t *testing.T) {
	tg := newTarget(t)
	x, port := startEngine(t, baseConfig(), nil)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "new", Kind: KindDirect})
	b, _ := json.Marshal(cfg)
	if err := x.Update(string(b)); err != nil {
		t.Fatal(err)
	}
	if x.Port() != port {
		t.Fatal("port changed")
	}
	if body, err := viaSOCKS(t, port, "new", testToken, tg.URL+"/new"); err != nil || body != "hello /new" {
		t.Fatalf("%q %v", body, err)
	}
	if err := x.Update(`{"token":"short"}`); err == nil {
		t.Fatal("bad config accepted")
	}
	// The old config stays after a bad update.
	if _, err := viaSOCKS(t, port, "new", testToken, tg.URL); err != nil {
		t.Fatal(err)
	}
}

func TestTestProfileReportsCountry(t *testing.T) {
	tg := newTarget(t)
	x, _ := startEngine(t, baseConfig(), nil)
	x.traceURL = tg.URL + "/cdn-cgi/trace"
	var res TestResult
	json.Unmarshal([]byte(x.TestProfile("direct", 5000)), &res)
	if !res.OK || res.Country != "DE" || res.IP != "203.0.113.7" {
		t.Fatalf("%+v", res)
	}
	json.Unmarshal([]byte(x.TestProfile("missing", 5000)), &res)
	if res.OK || res.Error == "" {
		t.Fatalf("missing profile: %+v", res)
	}
}

func TestStopClosesPort(t *testing.T) {
	x, port := startEngine(t, baseConfig(), nil)
	x.Stop()
	if _, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(port)); err == nil {
		t.Fatal("port still open after Stop")
	}
	if x.Port() != 0 {
		t.Fatal("Port() not 0 after Stop")
	}
}

func TestAppWideProfileFollowsUpdates(t *testing.T) {
	tg := newTarget(t)
	tor := newFakeSocks(t)
	cfg := baseConfig()
	cfg.TorSocksPort = tor.port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor})
	x, port := startEngine(t, cfg, nil)

	// "app" means Direct until set.
	if body, err := viaHTTP(t, port, AppUser, testToken, tg.URL+"/a", nil); err != nil || body != "hello /a" {
		t.Fatalf("%q %v", body, err)
	}
	if len(tor.seen()) != 0 {
		t.Fatal("went through Tor")
	}
	cfg.AppProfile = "tor"
	b, _ := json.Marshal(cfg)
	if err := x.Update(string(b)); err != nil {
		t.Fatal(err)
	}
	// Same credentials, new route: no new sign-in needed.
	if body, err := viaHTTP(t, port, AppUser, testToken, tg.URL+"/b", nil); err != nil || body != "hello /b" {
		t.Fatalf("%q %v", body, err)
	}
	if seen := tor.seen(); len(seen) != 1 || seen[0] != "onebrowser-tor" {
		t.Fatalf("tor saw %v", seen)
	}
	cfg.AppProfile = "missing"
	b, _ = json.Marshal(cfg)
	if err := x.Update(string(b)); err == nil {
		t.Fatal("unknown app profile accepted")
	}
	if ValidateConfig(`{"token":"0123456789abcdef0","profiles":[{"id":"app","kind":"direct"}]}`) == "" {
		t.Fatal("a profile may not be called app")
	}
}

func TestAliasesFollowUpdates(t *testing.T) {
	tg := newTarget(t)
	tor := newFakeSocks(t)
	cfg := baseConfig()
	cfg.TorSocksPort = tor.port()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "tor", Kind: KindTor})
	cfg.Aliases = map[string]string{"group-1": AppUser}
	x, port := startEngine(t, cfg, nil)

	// A group on the default follows "app", which is Direct here.
	if body, err := viaHTTP(t, port, "group-1", testToken, tg.URL+"/a", nil); err != nil || body != "hello /a" {
		t.Fatalf("%q %v", body, err)
	}
	if len(tor.seen()) != 0 {
		t.Fatal("went through Tor")
	}
	// The group moves to Tor; same sign-in, new route.
	cfg.Aliases["group-1"] = "tor"
	b, _ := json.Marshal(cfg)
	if err := x.Update(string(b)); err != nil {
		t.Fatal(err)
	}
	if body, err := viaHTTP(t, port, "group-1", testToken, tg.URL+"/b", nil); err != nil || body != "hello /b" {
		t.Fatalf("%q %v", body, err)
	}
	if seen := tor.seen(); len(seen) != 1 || seen[0] != "onebrowser-tor" {
		t.Fatalf("tor saw %v", seen)
	}
	// Unknown names are still refused.
	if _, err := viaHTTP(t, port, "group-2", testToken, tg.URL+"/c", nil); err == nil {
		t.Fatal("unknown alias accepted")
	}
	for _, bad := range []map[string]string{{"group-1": "missing"}, {"tor": AppUser}, {AppUser: "tor"}} {
		cfg.Aliases = bad
		b, _ = json.Marshal(cfg)
		if err := x.Update(string(b)); err == nil {
			t.Fatalf("bad aliases %v accepted", bad)
		}
	}
}
