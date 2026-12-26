package main

import (
	"bufio"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	onecore "github.com/ismailahmedmv/onebrowser/netcore"
)

// fronts gives each WebView2 browser process its own port.
//
// WebView2 takes a proxy only as a browser argument (--proxy-server), with no
// user name or password, and the engine needs both to know which profile a
// request is for. So each sign-in name ("app", a country profile id or a
// group's alias) gets a port of its own on 127.0.0.1. A front reads each
// proxy request, adds the sign-in, and passes it to the engine. After a
// CONNECT it only copies bytes, so HTTPS stays end to end.
//
// Once the app has set a password (listenAs with "password"), a front only
// serves requests that carry it, so other programs on the PC can't send
// traffic through the user's servers. WebView2 answers the 407 challenge
// through its BasicAuthenticationRequested event; the realm, which the app
// also chooses, tells the app the challenge is ours and not a website's.
type fronts struct {
	engine *onecore.Engine

	mu        sync.Mutex
	token     string
	password  string
	realm     string
	listeners map[string]net.Listener
	// paused stops all traffic, for when the app's new settings were refused
	// and the old route must not stay in use.
	paused bool
	conns  map[net.Conn]struct{}
}

// maxHead caps one request's line and headers, so a local program can't
// make a front buffer without limit.
const maxHead = 64 * 1024

func newFronts(e *onecore.Engine) *fronts {
	return &fronts{engine: e, listeners: map[string]net.Listener{}, conns: map[net.Conn]struct{}{}}
}

// setPaused turns all traffic off (closing open connections) or on again.
func (f *fronts) setPaused(on bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.paused = on
	if on {
		for c := range f.conns {
			c.Close()
		}
	}
}

// track adds a browser connection; false means traffic is paused.
func (f *fronts) track(c net.Conn) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.paused {
		return false
	}
	f.conns[c] = struct{}{}
	return true
}

func (f *fronts) untrack(c net.Conn) {
	f.mu.Lock()
	delete(f.conns, c)
	f.mu.Unlock()
}

func (f *fronts) setToken(t string) {
	f.mu.Lock()
	f.token = t
	f.mu.Unlock()
}

// setLock makes every front ask for password (any user name), naming realm.
func (f *fronts) setLock(password, realm string) {
	f.mu.Lock()
	f.password = password
	f.realm = realm
	f.mu.Unlock()
}

// allowed checks the browser's Proxy-Authorization against the password.
// The empty realm is returned when the request may go on.
func (f *fronts) allowed(req *http.Request) (ok bool, realm string) {
	f.mu.Lock()
	password, realm := f.password, f.realm
	f.mu.Unlock()
	if password == "" {
		return true, ""
	}
	h := req.Header.Get("Proxy-Authorization")
	const prefix = "Basic "
	if len(h) > len(prefix) && strings.EqualFold(h[:len(prefix)], prefix) {
		if raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(h[len(prefix):])); err == nil {
			if i := strings.IndexByte(string(raw), ':'); i >= 0 &&
				subtle.ConstantTimeCompare(raw[i+1:], []byte(password)) == 1 {
				return true, ""
			}
		}
	}
	if realm == "" {
		realm = "One Browser"
	}
	return false, realm
}

func (f *fronts) auth(user string) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return "Basic " + base64.StdEncoding.EncodeToString([]byte(user+":"+f.token))
}

// listen opens (or returns) the port for user. wanted is the port the app
// used last time, so browser processes started before a restart of this
// program still reach it; 0 or a taken port picks a free one. With exact, a
// taken port is an error instead: a browser already points at it, and
// whoever holds it now must not get its traffic or password.
func (f *fronts) listen(user string, wanted int, exact bool) (int, error) {
	if user == "" {
		return 0, errors.New("user is missing")
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if l, ok := f.listeners[user]; ok {
		return l.Addr().(*net.TCPAddr).Port, nil
	}
	var l net.Listener
	var err error
	if wanted > 0 && wanted < 65536 {
		l, err = net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(wanted))
		if err != nil && exact {
			return 0, fmt.Errorf("port %d is taken: %w", wanted, err)
		}
	}
	if l == nil {
		l, err = net.Listen("tcp", "127.0.0.1:0")
	}
	if err != nil {
		return 0, err
	}
	f.listeners[user] = l
	go f.accept(l, user)
	return l.Addr().(*net.TCPAddr).Port, nil
}

func (f *fronts) closeAll() {
	f.mu.Lock()
	defer f.mu.Unlock()
	for user, l := range f.listeners {
		l.Close()
		delete(f.listeners, user)
	}
}

func (f *fronts) accept(l net.Listener, user string) {
	for {
		c, err := l.Accept()
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				continue
			}
			return
		}
		go f.relay(c, user)
	}
}

func (f *fronts) relay(c net.Conn, user string) {
	defer closeGently(c)
	if !f.track(c) {
		writeError(c, http.StatusServiceUnavailable)
		return
	}
	defer f.untrack(c)
	port := f.engine.Port()
	if port == 0 {
		writeError(c, http.StatusServiceUnavailable)
		return
	}
	up, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(port), 5*time.Second)
	if err != nil {
		writeError(c, http.StatusBadGateway)
		return
	}
	defer up.Close()
	// The engine's answers go straight back.
	done := make(chan struct{})
	go func() {
		io.Copy(c, up)
		if tc, ok := c.(*net.TCPConn); ok {
			tc.CloseWrite()
		}
		close(done)
	}()
	limit := &io.LimitedReader{R: c, N: maxHead}
	br := bufio.NewReader(limit)
	for {
		limit.N = maxHead
		req, err := http.ReadRequest(br)
		if err != nil {
			break
		}
		if ok, realm := f.allowed(req); !ok {
			fmt.Fprintf(c, "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=%q\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", realm)
			break
		}
		// A body (or a tunnel after CONNECT) can be any size.
		limit.N = 1 << 62
		req.Header.Set("Proxy-Authorization", f.auth(user))
		if _, ok := req.Header["User-Agent"]; !ok {
			// Stop Go from adding its own.
			req.Header["User-Agent"] = []string{""}
		}
		if err := req.WriteProxy(up); err != nil {
			break
		}
		if req.Method == http.MethodConnect {
			// From here on it's the site's TLS; copy it as it is.
			io.Copy(up, br)
			break
		}
	}
	if tc, ok := up.(*net.TCPConn); ok {
		tc.CloseWrite()
	}
	<-done
}

// closeGently ends a browser connection so the last answer arrives. Windows
// resets a socket closed with request bytes still unread, and the browser
// then sees "connection aborted" instead of the 503 or 407; so stop sending,
// read what's left for a moment, then close.
func closeGently(c net.Conn) {
	if tc, ok := c.(*net.TCPConn); ok {
		tc.CloseWrite()
	}
	c.SetReadDeadline(time.Now().Add(2 * time.Second))
	io.Copy(io.Discard, io.LimitReader(c, maxHead))
	c.Close()
}

func writeError(c net.Conn, code int) {
	fmt.Fprintf(c, "HTTP/1.1 %d %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", code, http.StatusText(code))
}
