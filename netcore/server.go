package onecore

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	dialTimeout = 25 * time.Second
	// Tor may have to build a new path first, or look up an onion site.
	torDialTimeout = 90 * time.Second
	idleTimeout    = 5 * time.Minute
)

// handshakeTimeout is how long a web view may take to sign in. Shorter in tests.
var handshakeTimeout = 15 * time.Second

// serve accepts web view connections on 127.0.0.1. One port takes both
// SOCKS5 (iOS) and HTTP proxy requests (Android). Both need the profile id
// as user name and the token as password.
func (e *engine) serve(l net.Listener) {
	e.listenMu.Lock()
	e.listener = l
	e.listenMu.Unlock()
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		failures := 0
		for {
			l := e.currentListener()
			c, err := l.Accept()
			if err == nil {
				failures = 0
				e.track(c, true)
				e.wg.Add(1)
				go func() {
					defer e.wg.Done()
					defer e.track(c, false)
					defer c.Close()
					e.handle(c)
				}()
				continue
			}
			if e.closed.Load() {
				return
			}
			if l != e.currentListener() {
				failures = 0
				continue // Start replaced it
			}
			failures++
			// Too many open files passes by itself. Anything else that
			// repeats means the system took the port away.
			full := errors.Is(err, syscall.EMFILE) || errors.Is(err, syscall.ENFILE)
			if errors.Is(err, net.ErrClosed) || failures >= 5 && !full {
				if e.relisten(l) == nil {
					failures = 0
					continue
				}
			}
			select {
			case <-e.ctx.Done():
				return
			case <-time.After(min(5*time.Millisecond<<min(failures, 8), time.Second)):
			}
		}
	}()
}

func (e *engine) currentListener() net.Listener {
	e.listenMu.Lock()
	defer e.listenMu.Unlock()
	return e.listener
}

func (e *engine) port() int { return e.currentListener().Addr().(*net.TCPAddr).Port }

// relisten replaces a listener that stopped working, on the same port if it's
// free, since the web views point there.
func (e *engine) relisten(dead net.Listener) error {
	e.listenMu.Lock()
	defer e.listenMu.Unlock()
	if e.closed.Load() {
		return net.ErrClosed
	}
	if e.listener != dead {
		return nil // already replaced
	}
	dead.Close()
	l, err := net.Listen("tcp", dead.Addr().String())
	if err != nil {
		if l, err = net.Listen("tcp", "127.0.0.1:0"); err != nil {
			return err
		}
	}
	e.listener = l
	e.log("listening again on port %d", l.Addr().(*net.TCPAddr).Port)
	return nil
}

// ensureListening returns the port once a connection to it reaches this
// engine, listening again if it doesn't.
func (e *engine) ensureListening() (int, error) {
	l := e.currentListener()
	if !e.answers(l) {
		if err := e.relisten(l); err != nil {
			return 0, fmt.Errorf("the local port stopped working: %w", err)
		}
	}
	return e.port(), nil
}

// answers reports whether a connection to l's port arrives here. Being able to
// connect isn't enough: another app may have taken a port the system freed.
func (e *engine) answers(l net.Listener) bool {
	deadline := time.Now().Add(time.Second)
	c, err := net.DialTimeout("tcp", l.Addr().String(), time.Second)
	if err != nil {
		return false
	}
	defer c.Close()
	for {
		found := false
		e.conns.Range(func(k, _ any) bool {
			in, ok := k.(*net.TCPConn)
			found = ok && in.RemoteAddr().String() == c.LocalAddr().String()
			return !found
		})
		if found || time.Now().After(deadline) {
			return found
		}
		time.Sleep(200 * time.Microsecond)
	}
}

func (e *engine) track(c net.Conn, add bool) {
	if add {
		e.conns.Store(c, struct{}{})
		if e.closed.Load() {
			c.Close() // close() may have looked just before
		}
	} else {
		e.conns.Delete(c)
	}
}

// tunnel copies between the web view and the site until either is done, the
// engine stops, or this traffic has to go another way. route is
// currentRoute's answer from before the site was dialled.
func (e *engine) tunnel(c net.Conn, br *bufio.Reader, upstream net.Conn, user, host string, route route) {
	e.track(upstream, true)
	defer e.track(upstream, false)
	r := &routedConn{user: user, host: host, route: route, close: func() { c.Close(); upstream.Close() }}
	e.routed.Store(r, struct{}{})
	defer e.routed.Delete(r)
	if r.closeIfMoved(e) {
		return // that happened while dialling
	}
	pipe(c, br, upstream)
}

func (e *engine) handle(c net.Conn) {
	c.SetDeadline(time.Now().Add(handshakeTimeout))
	in := &headLimiter{r: c, left: maxHead}
	br := bufio.NewReader(in)
	first, err := br.Peek(1)
	if err != nil {
		return
	}
	if first[0] == 0x05 {
		e.handleSOCKS(c, br)
	} else {
		e.handleHTTP(c, br, in)
	}
}

// maxHead is the most a web view may send as one request's first line and
// headers. Other apps on the device can connect too, and this is read before
// the sign-in is checked, so it can't be left open.
const maxHead = 64 << 10

var errHeadTooLong = errors.New("request headers too long")

// headLimiter fails once left bytes were read; below zero there is no limit.
type headLimiter struct {
	r    io.Reader
	left int
}

func (h *headLimiter) Read(p []byte) (int, error) {
	if h.left < 0 {
		return h.r.Read(p)
	}
	if h.left == 0 {
		return 0, errHeadTooLong
	}
	n, err := h.r.Read(p[:min(len(p), h.left)])
	h.left -= n
	return n, err
}

// --- SOCKS5 ---------------------------------------------------------------

func (e *engine) handleSOCKS(c net.Conn, br *bufio.Reader) {
	var head [2]byte
	if _, err := io.ReadFull(br, head[:]); err != nil {
		return
	}
	methods := make([]byte, head[1])
	if _, err := io.ReadFull(br, methods); err != nil {
		return
	}
	hasUserPass := false
	for _, m := range methods {
		if m == 0x02 {
			hasUserPass = true
		}
	}
	if !hasUserPass {
		c.Write([]byte{0x05, 0xff})
		return
	}
	c.Write([]byte{0x05, 0x02})

	// RFC 1929 user name and password.
	var ver [2]byte
	if _, err := io.ReadFull(br, ver[:]); err != nil || ver[0] != 0x01 {
		return
	}
	user := make([]byte, ver[1])
	if _, err := io.ReadFull(br, user); err != nil {
		return
	}
	var plen [1]byte
	if _, err := io.ReadFull(br, plen[:]); err != nil {
		return
	}
	pass := make([]byte, plen[0])
	if _, err := io.ReadFull(br, pass); err != nil {
		return
	}
	if _, ok := e.checkAuth(string(user), string(pass)); !ok {
		c.Write([]byte{0x01, 0x01})
		return
	}
	c.Write([]byte{0x01, 0x00})
	// "app" stays as is, so each connection follows the app-wide profile.
	profile := string(user)

	var req [4]byte
	if _, err := io.ReadFull(br, req[:]); err != nil || req[0] != 0x05 {
		return
	}
	if req[1] != 0x01 { // only CONNECT
		socksReply(c, 0x07)
		return
	}
	var host string
	switch req[3] {
	case 0x01:
		var ip [4]byte
		if _, err := io.ReadFull(br, ip[:]); err != nil {
			return
		}
		host = net.IP(ip[:]).String()
	case 0x04:
		var ip [16]byte
		if _, err := io.ReadFull(br, ip[:]); err != nil {
			return
		}
		host = net.IP(ip[:]).String()
	case 0x03:
		var l [1]byte
		if _, err := io.ReadFull(br, l[:]); err != nil {
			return
		}
		name := make([]byte, l[0])
		if _, err := io.ReadFull(br, name); err != nil {
			return
		}
		host = string(name)
	default:
		socksReply(c, 0x08)
		return
	}
	var portBytes [2]byte
	if _, err := io.ReadFull(br, portBytes[:]); err != nil {
		return
	}
	addr := net.JoinHostPort(host, strconv.Itoa(int(binary.BigEndian.Uint16(portBytes[:]))))

	patience := e.patience(profile, host)
	ctx, cancel := context.WithTimeout(context.Background(), patience)
	c.SetDeadline(time.Now().Add(patience + time.Second))
	route := e.currentRoute(profile, host)
	upstream, err := e.dial(ctx, profile, addr)
	cancel()
	if err != nil {
		e.log("%s: %s: %v", profile, host, err)
		socksReply(c, socksErrorCode(err))
		return
	}
	defer upstream.Close()
	if err := socksReply(c, 0x00); err != nil {
		return
	}
	c.SetDeadline(time.Time{})
	e.tunnel(c, br, upstream, profile, host, route)
}

func socksReply(c net.Conn, code byte) error {
	_, err := c.Write([]byte{0x05, code, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
	return err
}

func socksErrorCode(err error) byte {
	if errors.Is(err, ErrLoopback) {
		return 0x02
	}
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return 0x06
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return 0x06
	}
	msg := err.Error()
	switch {
	case strings.Contains(msg, "refused"):
		return 0x05
	case strings.Contains(msg, "unreachable"):
		return 0x03
	case strings.Contains(msg, "no such site"), strings.Contains(msg, "no address"), strings.Contains(msg, "no such host"):
		return 0x04
	}
	return 0x01
}

// --- HTTP proxy -------------------------------------------------------------

func (e *engine) handleHTTP(c net.Conn, br *bufio.Reader, in *headLimiter) {
	// Idle connections to sites are reused only for the same sign-in and
	// config, so a request never goes out by an earlier one's route.
	var transport *http.Transport
	var transportUser string
	var transportCfg *Config
	var transportMoves int64
	defer func() {
		if transport != nil {
			transport.CloseIdleConnections()
		}
	}()
	for {
		in.left = maxHead
		req, err := http.ReadRequest(br)
		if err != nil {
			if in.left == 0 {
				writeStatus(c, http.StatusRequestHeaderFieldsTooLarge, "Connection: close\r\n")
			}
			return
		}
		in.left = -1 // bodies may be any size
		profile, ok := e.proxyAuth(req)
		if !ok {
			writeStatus(c, http.StatusProxyAuthRequired, "Proxy-Authenticate: Basic realm=\"One Browser\"\r\n")
			// Keep the connection so the web view can answer the challenge on it.
			if req.Body != nil {
				io.Copy(io.Discard, io.LimitReader(req.Body, 1<<20))
				req.Body.Close()
			}
			if req.Close {
				return
			}
			c.SetDeadline(time.Now().Add(handshakeTimeout))
			continue
		}
		if req.Method == http.MethodConnect {
			e.handleConnect(c, br, req, profile)
			return
		}
		e.mu.RLock()
		cfg := e.cfg
		e.mu.RUnlock()
		moves := e.moves.Load()
		if transport == nil || transportUser != profile || transportCfg != cfg || transportMoves != moves {
			if transport != nil {
				transport.CloseIdleConnections()
			}
			transport, transportUser, transportCfg, transportMoves = e.forwardTransport(profile), profile, cfg, moves
		}
		if !e.forward(c, br, req, transport, profile, moves) {
			return
		}
		c.SetDeadline(time.Now().Add(idleTimeout))
	}
}

func (e *engine) proxyAuth(req *http.Request) (string, bool) {
	h := req.Header.Get("Proxy-Authorization")
	const prefix = "Basic "
	if len(h) < len(prefix) || !strings.EqualFold(h[:len(prefix)], prefix) {
		return "", false
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(h[len(prefix):]))
	if err != nil {
		return "", false
	}
	user, pass, ok := strings.Cut(string(raw), ":")
	if !ok {
		return "", false
	}
	if _, ok := e.checkAuth(user, pass); !ok {
		return "", false
	}
	return user, true
}

func (e *engine) handleConnect(c net.Conn, br *bufio.Reader, req *http.Request, profile string) {
	addr := req.Host
	if _, _, err := net.SplitHostPort(addr); err != nil {
		addr = net.JoinHostPort(addr, "443")
	}
	host, _, _ := net.SplitHostPort(addr)
	patience := e.patience(profile, host)
	ctx, cancel := context.WithTimeout(context.Background(), patience)
	c.SetDeadline(time.Now().Add(patience + time.Second))
	route := e.currentRoute(profile, host)
	upstream, err := e.dial(ctx, profile, addr)
	cancel()
	if err != nil {
		e.log("%s: %s: %v", profile, addr, err)
		writeStatus(c, statusForError(err), "")
		return
	}
	defer upstream.Close()
	if _, err := io.WriteString(c, "HTTP/1.1 200 Connection established\r\n\r\n"); err != nil {
		return
	}
	c.SetDeadline(time.Time{})
	e.tunnel(c, br, upstream, profile, host, route)
}

// forwardTransport sends plain http:// requests through the profile.
func (e *engine) forwardTransport(profile string) *http.Transport {
	return &http.Transport{
		Proxy: nil,
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			host, _, _ := net.SplitHostPort(addr)
			ctx, cancel := context.WithTimeout(ctx, e.patience(profile, host))
			defer cancel()
			return e.dial(ctx, profile, addr)
		},
		MaxIdleConnsPerHost:   4,
		IdleConnTimeout:       60 * time.Second,
		ResponseHeaderTimeout: 60 * time.Second,
		DisableCompression:    true,
	}
}

var hopHeaders = []string{
	"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade",
}

// forward relays one plain-HTTP request. It reports whether the connection
// can take another request.
func (e *engine) forward(c net.Conn, br *bufio.Reader, req *http.Request, t *http.Transport, profile string, moves int64) bool {
	if req.URL.Scheme != "http" || req.URL.Host == "" {
		writeStatus(c, http.StatusBadRequest, "")
		return false
	}
	for _, f := range req.Header["Connection"] {
		for _, h := range strings.Split(f, ",") {
			req.Header.Del(strings.TrimSpace(h))
		}
	}
	for _, h := range hopHeaders {
		req.Header.Del(h)
	}
	// After a body, the connection isn't used again: a site may answer before
	// it has all of it, and the rest would be read as the next request.
	clientClose := req.Close || req.Body != http.NoBody
	req.RequestURI = ""
	req.Close = false
	ctx, cancel := context.WithCancel(e.ctx)
	defer cancel()
	req = req.WithContext(ctx)
	host := req.URL.Hostname()
	r := &routedConn{user: profile, host: host, route: e.currentRoute(profile, host), close: func() { cancel(); c.Close() }}
	e.routed.Store(r, struct{}{})
	defer e.routed.Delete(r)
	if e.moves.Load() != moves {
		return false // t may hold connections from before a closeRoute
	}
	// The sign-in deadline doesn't cover sending a big body.
	c.SetDeadline(time.Time{})
	if req.Body == http.NoBody {
		// Nothing more is due from the web view until it has its answer, so
		// if reading fails, it left: stop waiting for the site.
		watch := make(chan struct{})
		go func() {
			defer close(watch)
			if _, err := br.Peek(1); err != nil {
				cancel()
			}
		}()
		defer func() {
			c.SetReadDeadline(time.Now())
			<-watch
			c.SetReadDeadline(time.Time{})
		}()
	}
	resp, err := t.RoundTrip(req)
	if err != nil {
		e.log("http %s: %v", req.URL.Host, err)
		writeStatus(c, statusForError(err), "")
		return false
	}
	defer resp.Body.Close()
	for _, f := range resp.Header["Connection"] {
		for _, h := range strings.Split(f, ",") {
			resp.Header.Del(strings.TrimSpace(h))
		}
	}
	for _, h := range hopHeaders {
		resp.Header.Del(h)
	}
	if resp.ContentLength < 0 && len(resp.TransferEncoding) == 0 {
		// The body ends when the site closes, so ours has to end that way too.
		clientClose = true
	}
	resp.Close = clientClose
	if err := resp.Write(c); err != nil {
		return false
	}
	return !clientClose
}

func statusForError(err error) int {
	if errors.Is(err, ErrLoopback) {
		return http.StatusForbidden
	}
	var ne net.Error
	if (errors.As(err, &ne) && ne.Timeout()) || errors.Is(err, context.DeadlineExceeded) {
		return http.StatusGatewayTimeout
	}
	return http.StatusBadGateway
}

func writeStatus(c net.Conn, code int, extra string) {
	io.WriteString(c, "HTTP/1.1 "+strconv.Itoa(code)+" "+http.StatusText(code)+"\r\n"+extra+"Content-Length: 0\r\n\r\n")
}

// pipe copies both ways. When the site closes its side the web view gets a
// short while to finish, and the other way round.
func pipe(client net.Conn, clientReader *bufio.Reader, upstream net.Conn) {
	var once sync.Once
	closeBoth := func() {
		client.Close()
		upstream.Close()
	}
	defer once.Do(closeBoth)
	up := make(chan struct{})
	down := make(chan struct{})
	go func() {
		defer close(up)
		// Send anything the web view sent early, then the rest.
		if n := clientReader.Buffered(); n > 0 {
			buf, _ := clientReader.Peek(n)
			if _, err := upstream.Write(buf); err != nil {
				once.Do(closeBoth)
				return
			}
			clientReader.Discard(n)
		}
		io.Copy(upstream, client)
		closeWrite(upstream)
	}()
	go func() {
		defer close(down)
		io.Copy(client, upstream)
		closeWrite(client)
	}()
	select {
	case <-down:
		select {
		case <-up:
		case <-time.After(5 * time.Second):
		}
	case <-up:
		select {
		case <-down:
		case <-time.After(30 * time.Second):
		}
	}
}

func closeWrite(c net.Conn) {
	type cw interface{ CloseWrite() error }
	if x, ok := c.(cw); ok {
		x.CloseWrite()
	}
}
