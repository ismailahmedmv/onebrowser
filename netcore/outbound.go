package onecore

import (
	"bufio"
	"context"
	"crypto/tls"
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
	"time"
)

// Outbound opens TCP connections to "host:port" through one profile.
type Outbound interface {
	Dial(ctx context.Context, addr string) (net.Conn, error)
	Close() error
}

// ErrLoopback is returned for requests to this device's own addresses.
var ErrLoopback = errors.New("requests to this device are not allowed")

var errOnionNeedsTor = errors.New("no address for an .onion site outside Tor")

// directDialer dials straight out, looking names up with the given resolver.
type directDialer struct {
	resolver      Resolver
	allowLoopback bool
	dialer        net.Dialer
}

func newDirectDialer(r Resolver, allowLoopback bool) *directDialer {
	return &directDialer{
		resolver:      r,
		allowLoopback: allowLoopback,
		dialer:        net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second},
	}
}

func (d *directDialer) Dial(ctx context.Context, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	// Onion names exist only inside Tor. Asking DNS for one would tell the
	// network which site it is (RFC 7686).
	if strings.HasSuffix(canonicalName(host), ".onion.") {
		return nil, errOnionNeedsTor
	}
	ips, err := d.resolver.LookupIP(ctx, host)
	if err != nil {
		return nil, err
	}
	var lastErr error
	for i, ip := range ips {
		if !d.allowLoopback && isLoopbackIP(ip) {
			lastErr = ErrLoopback
			continue
		}
		// Give each address a fair share of the time left, and the last one all of it.
		attemptCtx := ctx
		var cancel context.CancelFunc = func() {}
		if deadline, ok := ctx.Deadline(); ok && i < len(ips)-1 {
			share := time.Until(deadline) / time.Duration(len(ips)-i)
			if share > 4*time.Second {
				share = 4 * time.Second
			}
			attemptCtx, cancel = context.WithTimeout(ctx, share)
		}
		c, err := d.dialer.DialContext(attemptCtx, "tcp", net.JoinHostPort(ip.String(), port))
		cancel()
		if err == nil {
			return c, nil
		}
		lastErr = err
		if ctx.Err() != nil {
			break
		}
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("no address for %s", host)
	}
	return nil, lastErr
}

func (d *directDialer) Close() error { return nil }

func isLoopbackIP(ip net.IP) bool {
	return ip.IsLoopback() || ip.IsUnspecified()
}

func isLoopbackHost(host string) bool {
	if ip := net.ParseIP(host); ip != nil {
		return isLoopbackIP(ip)
	}
	h := canonicalName(host)
	return h == "localhost." || len(h) > 11 && h[len(h)-11:] == ".localhost."
}

// socksOutbound speaks SOCKS5 (RFC 1928, 1929) to an upstream server. Names
// are sent to the server, so they are looked up at the far end.
type socksOutbound struct {
	server   string
	username string
	password string
	via      func(ctx context.Context, addr string) (net.Conn, error)
}

func (s *socksOutbound) Dial(ctx context.Context, addr string) (net.Conn, error) {
	conn, err := s.via(ctx, s.server)
	if err != nil {
		return nil, fmt.Errorf("couldn't reach the SOCKS5 server: %w", err)
	}
	stop := closeOnCancel(ctx, conn)
	err = socksHandshake(conn, addr, s.username, s.password)
	if !stop() {
		conn.Close()
		return nil, ctx.Err()
	}
	if err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

func (s *socksOutbound) Close() error { return nil }

func socksHandshake(conn net.Conn, addr, user, pass string) error {
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	port, err := strconv.Atoi(portStr)
	if err != nil {
		return err
	}
	methods := []byte{0x00}
	if user != "" || pass != "" {
		methods = []byte{0x02}
	}
	if _, err := conn.Write(append([]byte{0x05, byte(len(methods))}, methods...)); err != nil {
		return err
	}
	var reply [2]byte
	if _, err := io.ReadFull(conn, reply[:]); err != nil {
		return fmt.Errorf("SOCKS5 server closed the connection: %w", err)
	}
	if reply[0] != 0x05 {
		return errors.New("the server is not a SOCKS5 proxy")
	}
	switch reply[1] {
	case 0x00:
	case 0x02:
		if len(user) > 255 || len(pass) > 255 {
			return errors.New("SOCKS5 user name or password is too long")
		}
		msg := []byte{0x01, byte(len(user))}
		msg = append(msg, user...)
		msg = append(msg, byte(len(pass)))
		msg = append(msg, pass...)
		if _, err := conn.Write(msg); err != nil {
			return err
		}
		if _, err := io.ReadFull(conn, reply[:]); err != nil {
			return err
		}
		if reply[1] != 0x00 {
			return errors.New("the SOCKS5 server didn't accept the user name or password")
		}
	case 0xff:
		return errors.New("the SOCKS5 server needs a user name and password")
	default:
		return fmt.Errorf("SOCKS5 server asked for unsupported sign-in method %d", reply[1])
	}

	req := []byte{0x05, 0x01, 0x00}
	if ip := net.ParseIP(host); ip != nil {
		if ip4 := ip.To4(); ip4 != nil {
			req = append(req, 0x01)
			req = append(req, ip4...)
		} else {
			req = append(req, 0x04)
			req = append(req, ip.To16()...)
		}
	} else {
		if len(host) > 255 {
			return errors.New("site name too long")
		}
		req = append(req, 0x03, byte(len(host)))
		req = append(req, host...)
	}
	req = binary.BigEndian.AppendUint16(req, uint16(port))
	if _, err := conn.Write(req); err != nil {
		return err
	}
	var head [4]byte
	if _, err := io.ReadFull(conn, head[:]); err != nil {
		return err
	}
	if head[1] != 0x00 {
		return fmt.Errorf("SOCKS5 server couldn't connect: %s", socksReplyText(head[1]))
	}
	var skip int
	switch head[3] {
	case 0x01:
		skip = 4
	case 0x04:
		skip = 16
	case 0x03:
		var l [1]byte
		if _, err := io.ReadFull(conn, l[:]); err != nil {
			return err
		}
		skip = int(l[0])
	default:
		return errors.New("SOCKS5 server sent a bad reply")
	}
	_, err = io.CopyN(io.Discard, conn, int64(skip+2))
	return err
}

func socksReplyText(code byte) string {
	switch code {
	case 0x01:
		return "server failure"
	case 0x02:
		return "not allowed by the server's rules"
	case 0x03:
		return "network unreachable"
	case 0x04:
		return "site unreachable"
	case 0x05:
		return "connection refused"
	case 0x06:
		return "timed out"
	case 0x07:
		return "command not supported"
	case 0x08:
		return "address type not supported"
	}
	return fmt.Sprintf("error %d", code)
}

// httpOutbound uses an HTTP proxy's CONNECT method, over TLS for HTTPS proxies.
type httpOutbound struct {
	server   string
	username string
	password string
	tls      *tls.Config // nil for plain HTTP proxies
	via      func(ctx context.Context, addr string) (net.Conn, error)
}

func (h *httpOutbound) Dial(ctx context.Context, addr string) (net.Conn, error) {
	raw, err := h.via(ctx, h.server)
	if err != nil {
		return nil, fmt.Errorf("couldn't reach the proxy: %w", err)
	}
	conn := raw
	if h.tls != nil {
		tc := tls.Client(raw, h.tls)
		if err := tc.HandshakeContext(ctx); err != nil {
			raw.Close()
			return nil, fmt.Errorf("couldn't make a secure connection to the proxy: %w", err)
		}
		conn = tc
	}
	stop := closeOnCancel(ctx, conn)
	br, err := httpConnect(conn, addr, h.username, h.password)
	if !stop() {
		conn.Close()
		return nil, ctx.Err()
	}
	if err != nil {
		conn.Close()
		return nil, err
	}
	if br.Buffered() > 0 {
		return &bufferedConn{Conn: conn, r: br}, nil
	}
	return conn, nil
}

func (h *httpOutbound) Close() error { return nil }

func httpConnect(conn net.Conn, addr, user, pass string) (*bufio.Reader, error) {
	req := "CONNECT " + addr + " HTTP/1.1\r\nHost: " + addr + "\r\n"
	if user != "" || pass != "" {
		req += "Proxy-Authorization: Basic " + base64.StdEncoding.EncodeToString([]byte(user+":"+pass)) + "\r\n"
	}
	req += "\r\n"
	if _, err := io.WriteString(conn, req); err != nil {
		return nil, err
	}
	br := bufio.NewReader(conn)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil {
		return nil, fmt.Errorf("proxy sent a bad reply: %w", err)
	}
	if resp.StatusCode == http.StatusProxyAuthRequired {
		return nil, errors.New("the proxy didn't accept the user name or password")
	}
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return nil, fmt.Errorf("proxy couldn't connect: %s", resp.Status)
	}
	return br, nil
}

type bufferedConn struct {
	net.Conn
	r *bufio.Reader
}

func (b *bufferedConn) Read(p []byte) (int, error) { return b.r.Read(p) }

// closeOnCancel makes conn's reads and writes fail if ctx ends before stop is
// called. stop reports whether the connection is still usable; calling it
// again gives the same answer.
func closeOnCancel(ctx context.Context, conn net.Conn) (stop func() bool) {
	done := make(chan struct{})
	exited := make(chan bool, 1)
	go func() {
		select {
		case <-ctx.Done():
			conn.SetDeadline(time.Now())
			exited <- true
		case <-done:
			exited <- false
		}
	}()
	return sync.OnceValue(func() bool {
		close(done)
		return !<-exited
	})
}
