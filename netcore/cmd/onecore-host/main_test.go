package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

// client drives a host over pipes, as the Windows app does.
type client struct {
	t   *testing.T
	in  *io.PipeWriter
	out *bufio.Scanner
	n   int64
}

func startHost(t *testing.T) *client {
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	h := newHost(outW)
	go func() {
		h.run(inR)
		h.close()
		outW.Close()
	}()
	t.Cleanup(func() { inW.Close() })
	return &client{t: t, in: inW, out: bufio.NewScanner(outR)}
}

func (c *client) call(method string, params any) (json.RawMessage, string) {
	c.t.Helper()
	c.n++
	b, _ := json.Marshal(map[string]any{"id": c.n, "method": method, "params": params})
	if _, err := c.in.Write(append(b, '\n')); err != nil {
		c.t.Fatal(err)
	}
	for c.out.Scan() {
		var r struct {
			ID     int64           `json:"id"`
			Result json.RawMessage `json:"result"`
			Error  string          `json:"error"`
			Log    string          `json:"log"`
		}
		if err := json.Unmarshal(c.out.Bytes(), &r); err != nil {
			c.t.Fatalf("bad line %q: %v", c.out.Text(), err)
		}
		if r.Log != "" || r.ID != c.n {
			continue
		}
		return r.Result, r.Error
	}
	c.t.Fatal("host closed")
	return nil, ""
}

const token = "0123456789abcdef0123456789abcdef"

func config() map[string]any {
	return map[string]any{
		"token":         token,
		"profiles":      []map[string]any{{"id": "direct", "kind": "direct"}},
		"dns":           map[string]any{"mode": "system"},
		"appProfile":    "direct",
		"allowLoopback": true,
	}
}

func TestVersionAndUnknownMethod(t *testing.T) {
	c := startHost(t)
	res, errMsg := c.call("version", nil)
	if errMsg != "" || !strings.HasPrefix(string(res), `"`) {
		t.Fatalf("version: %s %s", res, errMsg)
	}
	if _, errMsg := c.call("nope", nil); !strings.Contains(errMsg, "unknown method") {
		t.Fatalf("want unknown method, got %q", errMsg)
	}
}

func TestBadConfigIsAnError(t *testing.T) {
	c := startHost(t)
	if _, errMsg := c.call("start", map[string]any{"config": map[string]any{"token": "short"}}); errMsg == "" {
		t.Fatal("short token was accepted")
	}
	res, _ := c.call("validateConfig", map[string]any{"config": map[string]any{"token": "short"}})
	if !strings.Contains(string(res), "token") {
		t.Fatalf("validateConfig said %s", res)
	}
}

func TestFrontSignsInForPlainHTTPAndConnect(t *testing.T) {
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("the sign-in reached the site")
		}
		fmt.Fprint(w, "hello "+r.URL.Path)
	}))
	defer site.Close()

	c := startHost(t)
	if _, errMsg := c.call("start", map[string]any{"config": config()}); errMsg != "" {
		t.Fatal(errMsg)
	}
	res, errMsg := c.call("listenAs", map[string]any{"user": "app"})
	if errMsg != "" {
		t.Fatal(errMsg)
	}
	var front struct{ Port int }
	json.Unmarshal(res, &front)
	again, _ := c.call("listenAs", map[string]any{"user": "app"})
	if string(again) != string(res) {
		t.Fatalf("second listenAs gave %s, want %s", again, res)
	}

	proxyURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", front.Port))
	// Plain HTTP, two requests on one kept-alive connection.
	plain := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)}, Timeout: 10 * time.Second}
	for _, path := range []string{"/one", "/two"} {
		resp, err := plain.Get(site.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if string(body) != "hello "+path {
			t.Fatalf("got %q", body)
		}
	}
	// CONNECT tunnel (how HTTPS pages load).
	conn, err := net.Dial("tcp", proxyURL.Host)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	siteHost := strings.TrimPrefix(site.URL, "http://")
	fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", siteHost, siteHost)
	br := bufio.NewReader(conn)
	resp, err := http.ReadResponse(br, nil)
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("CONNECT: %v %v", resp, err)
	}
	fmt.Fprintf(conn, "GET /tunnel HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", siteHost)
	resp, err = http.ReadResponse(br, nil)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	if string(body) != "hello /tunnel" {
		t.Fatalf("tunnel got %q", body)
	}
}

func TestFrontForUnknownProfileIsRefused(t *testing.T) {
	c := startHost(t)
	c.call("start", map[string]any{"config": config()})
	res, _ := c.call("listenAs", map[string]any{"user": "gone"})
	var front struct{ Port int }
	json.Unmarshal(res, &front)
	proxyURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", front.Port))
	cl := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)}, Timeout: 10 * time.Second}
	resp, err := cl.Get("http://example.com/")
	if err == nil {
		resp.Body.Close()
		if resp.StatusCode != http.StatusProxyAuthRequired {
			t.Fatalf("unknown profile got %d", resp.StatusCode)
		}
	}
}

func TestFrontReusesWantedPort(t *testing.T) {
	c := startHost(t)
	c.call("start", map[string]any{"config": config()})
	l, _ := net.Listen("tcp", "127.0.0.1:0")
	free := l.Addr().(*net.TCPAddr).Port
	l.Close()
	res, _ := c.call("listenAs", map[string]any{"user": "app", "port": free})
	if string(res) != fmt.Sprintf(`{"port":%d}`, free) {
		t.Fatalf("got %s, want port %d", res, free)
	}
}

func TestFrontRefusesATakenPortWhenExact(t *testing.T) {
	c := startHost(t)
	c.call("start", map[string]any{"config": config()})
	taken, _ := net.Listen("tcp", "127.0.0.1:0")
	defer taken.Close()
	port := taken.Addr().(*net.TCPAddr).Port
	if res, errMsg := c.call("listenAs", map[string]any{"user": "app", "port": port, "exact": true}); errMsg == "" {
		t.Fatalf("exact listen on a taken port gave %s", res)
	}
	// Without exact (a new launch, no browser yet) another port is fine.
	res, errMsg := c.call("listenAs", map[string]any{"user": "app", "port": port})
	if errMsg != "" || string(res) == fmt.Sprintf(`{"port":%d}`, port) {
		t.Fatalf("got %s %s", res, errMsg)
	}
}

func TestTorrcOptionsPassThrough(t *testing.T) {
	c := startHost(t)
	res, errMsg := c.call("torrcOptions", map[string]any{"exitCountry": "de", "bridges": []string{}, "transportPorts": map[string]int{}})
	if errMsg != "" || !strings.Contains(string(res), "ExitNodes {de}") {
		t.Fatalf("got %s %s", res, errMsg)
	}
}

func TestPauseStopsAndResumesTraffic(t *testing.T) {
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "ok") }))
	defer site.Close()
	c := startHost(t)
	c.call("start", map[string]any{"config": config()})
	res, _ := c.call("listenAs", map[string]any{"user": "app"})
	var front struct{ Port int }
	json.Unmarshal(res, &front)
	proxyURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", front.Port))
	get := func() int {
		cl := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL), DisableKeepAlives: true}, Timeout: 10 * time.Second}
		resp, err := cl.Get(site.URL)
		if err != nil {
			return 0
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	if got := get(); got != http.StatusOK {
		t.Fatalf("before pause got %d", got)
	}
	if _, e := c.call("pause", map[string]any{"paused": true}); e != "" {
		t.Fatal(e)
	}
	if got := get(); got != http.StatusServiceUnavailable {
		t.Fatalf("paused got %d, want 503", got)
	}
	c.call("pause", map[string]any{"paused": false})
	if got := get(); got != http.StatusOK {
		t.Fatalf("after pause got %d", got)
	}
}

func TestFrontCapsRequestHeads(t *testing.T) {
	c := startHost(t)
	c.call("start", map[string]any{"config": config()})
	res, _ := c.call("listenAs", map[string]any{"user": "app"})
	var front struct{ Port int }
	json.Unmarshal(res, &front)
	conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", front.Port))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	// An endless header: the front must hang up rather than keep reading.
	go func() {
		fmt.Fprint(conn, "GET http://example.com/ HTTP/1.1\r\nX-Long: ")
		chunk := strings.Repeat("a", 4096)
		for i := 0; i < 64; i++ {
			if _, err := conn.Write([]byte(chunk)); err != nil {
				return
			}
		}
	}()
	buf := make([]byte, 1)
	if _, err := conn.Read(buf); err == nil {
		// Some answer is fine too (an error status); what matters is it ends.
		return
	} else if ne, ok := err.(net.Error); ok && ne.Timeout() {
		t.Fatal("the front kept reading a header past the limit")
	}
}

func TestLockedFrontNeedsThePassword(t *testing.T) {
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("a sign-in reached the site")
		}
		fmt.Fprint(w, "hello")
	}))
	defer site.Close()

	c := startHost(t)
	if _, errMsg := c.call("start", map[string]any{"config": config()}); errMsg != "" {
		t.Fatal(errMsg)
	}
	res, errMsg := c.call("listenAs", map[string]any{"user": "app", "password": "s3cret", "realm": "One Browser 1a2b"})
	if errMsg != "" {
		t.Fatal(errMsg)
	}
	var front struct{ Port int }
	json.Unmarshal(res, &front)

	get := func(user *url.Userinfo) *http.Response {
		t.Helper()
		proxyURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", front.Port))
		proxyURL.User = user
		cl := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)}, Timeout: 10 * time.Second}
		resp, err := cl.Get(site.URL + "/")
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}
	for _, user := range []*url.Userinfo{nil, url.UserPassword("onebrowser", "wrong")} {
		resp := get(user)
		resp.Body.Close()
		if resp.StatusCode != http.StatusProxyAuthRequired {
			t.Fatalf("without the password got %d", resp.StatusCode)
		}
		if got := resp.Header.Get("Proxy-Authenticate"); got != `Basic realm="One Browser 1a2b"` {
			t.Fatalf("challenge %q", got)
		}
	}
	resp := get(url.UserPassword("onebrowser", "s3cret"))
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "hello" {
		t.Fatalf("with the password got %d %q", resp.StatusCode, body)
	}

	// CONNECT (HTTPS) is refused the same way.
	conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", front.Port))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	siteHost := strings.TrimPrefix(site.URL, "http://")
	fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", siteHost, siteHost)
	r, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil || r.StatusCode != http.StatusProxyAuthRequired {
		t.Fatalf("CONNECT without the password: %v %v", r, err)
	}
}
