package onecore

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/net/http2"
)

// The ways VLESS can be carried besides plain TCP: WebSocket, HTTPUpgrade,
// gRPC ("gun") and XHTTP (stream-one mode), each written from its protocol.

func (o *vlessOutbound) hostHeader() string {
	v := o.p.VLESS
	switch {
	case v.HostHeader != "":
		return v.HostHeader
	case v.SNI != "":
		return v.SNI
	}
	return o.p.Host
}

var errBadVLESSAddress = errors.New("the VLESS host or path isn't valid")

func (o *vlessOutbound) secured() bool { return o.reality != nil || o.tls != nil }

// normalPath gives a path with a leading "/" and, if asked, a trailing one.
func normalPath(p string, trailing bool) (path, query string) {
	path, query, _ = strings.Cut(p, "?")
	if !strings.HasPrefix(path, "/") {
		path = "/" + path
	}
	if trailing && !strings.HasSuffix(path, "/") {
		path += "/"
	}
	return path, query
}

func (o *vlessOutbound) dialTransport(ctx context.Context) (net.Conn, error) {
	switch o.network {
	case "ws":
		return o.dialWebSocket(ctx)
	case "httpupgrade":
		return o.dialHTTPUpgrade(ctx)
	case "grpc":
		return o.dialGRPC(ctx)
	case "xhttp":
		return o.dialXHTTP(ctx)
	}
	return nil, fmt.Errorf("VLESS transport %q isn't supported", o.network)
}

// region WebSocket

func (o *vlessOutbound) dialWebSocket(ctx context.Context) (net.Conn, error) {
	path, query := normalPath(o.p.VLESS.Path, false)
	u := url.URL{Scheme: "ws", Host: o.hostHeader(), Path: path, RawQuery: query}
	dialer := websocket.Dialer{HandshakeTimeout: 15 * time.Second, ReadBufferSize: 16 << 10, WriteBufferSize: 16 << 10}
	dial := func(ctx context.Context, _, _ string) (net.Conn, error) {
		c, _, _, err := o.secure(ctx, []string{"http/1.1"})
		return c, err
	}
	if o.secured() {
		u.Scheme = "wss"
		dialer.NetDialTLSContext = dial
	} else {
		dialer.NetDialContext = dial
	}
	header := http.Header{}
	header.Set("User-Agent", browserUserAgent)
	ws, resp, err := dialer.DialContext(ctx, u.String(), header)
	if err != nil {
		if resp != nil {
			return nil, fmt.Errorf("WebSocket: the server answered %s", resp.Status)
		}
		return nil, fmt.Errorf("WebSocket: %w", err)
	}
	return &wsConn{Conn: ws}, nil
}

type wsConn struct {
	*websocket.Conn
	wmu    sync.Mutex
	reader io.Reader
}

func (c *wsConn) Read(p []byte) (int, error) {
	for {
		if c.reader == nil {
			_, r, err := c.NextReader()
			if err != nil {
				var ce *websocket.CloseError
				if errors.As(err, &ce) {
					return 0, io.EOF
				}
				return 0, err
			}
			c.reader = r
		}
		n, err := c.reader.Read(p)
		if err == io.EOF {
			c.reader = nil
			if n > 0 {
				return n, nil
			}
			continue
		}
		return n, err
	}
}

func (c *wsConn) Write(p []byte) (int, error) {
	c.wmu.Lock()
	defer c.wmu.Unlock()
	if err := c.WriteMessage(websocket.BinaryMessage, p); err != nil {
		return 0, err
	}
	return len(p), nil
}

func (c *wsConn) SetDeadline(t time.Time) error {
	c.SetReadDeadline(t)
	return c.SetWriteDeadline(t)
}

// endregion

// region HTTPUpgrade

func (o *vlessOutbound) dialHTTPUpgrade(ctx context.Context) (net.Conn, error) {
	conn, _, _, err := o.secure(ctx, []string{"http/1.1"})
	if err != nil {
		return nil, err
	}
	path, query := normalPath(o.p.VLESS.Path, false)
	u := url.URL{Scheme: "http", Host: o.hostHeader(), Path: path, RawQuery: query}
	req, err := http.NewRequest(http.MethodGet, u.String(), nil)
	if err != nil {
		conn.Close()
		return nil, errBadVLESSAddress
	}
	req.Header.Set("User-Agent", browserUserAgent)
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	stop := closeOnCancel(ctx, conn)
	err = req.Write(conn)
	var resp *http.Response
	br := bufio.NewReader(conn)
	if err == nil {
		resp, err = http.ReadResponse(br, req)
	}
	if !stop() {
		conn.Close()
		return nil, ctx.Err()
	}
	if err != nil {
		conn.Close()
		return nil, fmt.Errorf("HTTPUpgrade: %w", err)
	}
	if resp.StatusCode != http.StatusSwitchingProtocols ||
		!strings.EqualFold(resp.Header.Get("Upgrade"), "websocket") {
		conn.Close()
		return nil, fmt.Errorf("HTTPUpgrade: the server answered %s", resp.Status)
	}
	return &bufferedConn{Conn: conn, r: br}, nil
}

// endregion

// region HTTP/2 (gRPC and XHTTP)

// h2Stream is one HTTP/2 request whose body and response body form a
// two-way stream.
type h2Stream struct {
	body   *io.PipeWriter
	cc     *http2.ClientConn
	ready  chan struct{} // closed once the response (or an error) is in
	resp   io.ReadCloser
	err    error
	local  net.Addr
	remote net.Addr
	frame  func([]byte) []byte // wraps each write (gRPC framing)
	reader io.Reader
}

func (o *vlessOutbound) openH2(ctx context.Context, path string, header http.Header, frame func([]byte) []byte, unframe func(io.Reader) io.Reader) (net.Conn, error) {
	conn, _, _, err := o.secure(ctx, []string{"h2"})
	if err != nil {
		return nil, err
	}
	scheme := "https"
	if !o.secured() {
		scheme = "http"
	}
	pr, pw := io.Pipe()
	u := url.URL{Scheme: scheme, Host: o.hostHeader(), Path: path}
	if plain, err := url.PathUnescape(path); err == nil && frame != nil {
		u.Path, u.RawPath = plain, path // grpcPath is already escaped
	}
	// The request lives as long as the connection, not the dial.
	req, err := http.NewRequestWithContext(context.WithoutCancel(ctx), http.MethodPost, u.String(), pr)
	if err != nil {
		conn.Close()
		return nil, errBadVLESSAddress
	}
	tr := &http2.Transport{AllowHTTP: !o.secured(), ReadIdleTimeout: 30 * time.Second, PingTimeout: 15 * time.Second}
	cc, err := tr.NewClientConn(conn)
	if err != nil {
		conn.Close()
		return nil, err
	}
	req.Header = header
	req.ContentLength = -1
	s := &h2Stream{body: pw, cc: cc, local: conn.LocalAddr(), remote: conn.RemoteAddr(), frame: frame, ready: make(chan struct{})}
	// Some servers (gRPC) answer only once data arrives, so the response is
	// waited for on the first read, not here.
	go func() {
		defer close(s.ready)
		resp, err := cc.RoundTrip(req)
		if err != nil {
			s.err = err
			return
		}
		if resp.StatusCode != http.StatusOK {
			resp.Body.Close()
			s.err = fmt.Errorf("the server answered %s", resp.Status)
			return
		}
		s.resp = resp.Body
		s.reader = resp.Body
		if unframe != nil {
			s.reader = unframe(resp.Body)
		}
	}()
	return s, nil
}

func (s *h2Stream) Read(p []byte) (int, error) {
	<-s.ready
	if s.err != nil {
		return 0, s.err
	}
	return s.reader.Read(p)
}

func (s *h2Stream) Write(p []byte) (int, error) {
	data := p
	if s.frame != nil {
		data = s.frame(p)
	}
	if _, err := s.body.Write(data); err != nil {
		return 0, err
	}
	return len(p), nil
}

func (s *h2Stream) Close() error {
	s.body.Close()
	err := s.cc.Close()
	select {
	case <-s.ready:
		if s.resp != nil {
			s.resp.Close()
		}
	default:
	}
	return err
}

func (s *h2Stream) LocalAddr() net.Addr                { return s.local }
func (s *h2Stream) RemoteAddr() net.Addr               { return s.remote }
func (s *h2Stream) SetDeadline(t time.Time) error      { return nil }
func (s *h2Stream) SetReadDeadline(t time.Time) error  { return nil }
func (s *h2Stream) SetWriteDeadline(t time.Time) error { return nil }

// gRPC "gun": each write is a gRPC message holding a Hunk { bytes data = 1 }.
func (o *vlessOutbound) dialGRPC(ctx context.Context) (net.Conn, error) {
	path := grpcPath(o.p.VLESS.ServiceName)
	header := http.Header{}
	header.Set("Content-Type", "application/grpc")
	header.Set("Te", "trailers")
	header.Set("User-Agent", "grpc-go/1.70.0")
	c, err := o.openH2(ctx, path, header, grpcFrame, func(r io.Reader) io.Reader { return &grpcReader{r: bufio.NewReader(r)} })
	if err != nil {
		return nil, fmt.Errorf("gRPC: %w", err)
	}
	return c, nil
}

// grpcPath is "/<service>/Tun", or a custom "/a/b/Name" path.
func grpcPath(service string) string {
	if !strings.HasPrefix(service, "/") {
		return "/" + url.PathEscape(service) + "/Tun"
	}
	last := strings.LastIndex(service, "/")
	name, _, _ := strings.Cut(service[last+1:], "|")
	if last < 1 {
		return "/" + "/" + url.PathEscape(name)
	}
	parts := strings.Split(service[1:last], "/")
	for i := range parts {
		parts[i] = url.PathEscape(parts[i])
	}
	return "/" + strings.Join(parts, "/") + "/" + url.PathEscape(name)
}

func grpcFrame(p []byte) []byte {
	var hunk []byte
	hunk = append(hunk, 0x0a)
	hunk = binary.AppendUvarint(hunk, uint64(len(p)))
	hunk = append(hunk, p...)
	out := make([]byte, 5, 5+len(hunk))
	binary.BigEndian.PutUint32(out[1:], uint32(len(hunk)))
	return append(out, hunk...)
}

// maxGRPCMessage is far above what servers send (gRPC's own limit is 4 MB);
// a larger length is a broken or hostile answer, not worth the memory.
const maxGRPCMessage = 16 << 20

type grpcReader struct {
	r       *bufio.Reader
	pending []byte
}

func (g *grpcReader) Read(p []byte) (int, error) {
	for len(g.pending) == 0 {
		var head [5]byte
		if _, err := io.ReadFull(g.r, head[:]); err != nil {
			return 0, err
		}
		size := binary.BigEndian.Uint32(head[1:])
		if head[0] != 0 || size > maxGRPCMessage {
			return 0, errors.New("gRPC: bad message")
		}
		msg := make([]byte, size)
		if _, err := io.ReadFull(g.r, msg); err != nil {
			return 0, err
		}
		// Hunk: field 1, bytes. Other fields are skipped.
		for b := bytes.NewReader(msg); b.Len() > 0; {
			key, err := binary.ReadUvarint(b)
			if err != nil {
				return 0, err
			}
			if key&7 != 2 {
				return 0, errors.New("gRPC: unexpected message")
			}
			n, err := binary.ReadUvarint(b)
			if err != nil || n > uint64(b.Len()) {
				return 0, errors.New("gRPC: bad message")
			}
			field := make([]byte, n)
			b.Read(field)
			if key>>3 == 1 {
				g.pending = append(g.pending, field...)
			}
		}
	}
	n := copy(p, g.pending)
	g.pending = g.pending[n:]
	return n, nil
}

// XHTTP stream-one: one POST whose body is the upload and whose response
// is the download. Servers want random padding of 100–1000 bytes in the
// Referer's x_padding.
func (o *vlessOutbound) dialXHTTP(ctx context.Context) (net.Conn, error) {
	path, _ := normalPath(o.p.VLESS.Path, true)
	header := http.Header{}
	header.Set("User-Agent", browserUserAgent)
	header.Set("Content-Type", "application/grpc")
	scheme := "https"
	if !o.secured() {
		scheme = "http"
	}
	padding := strings.Repeat("X", 100+randBelow(900))
	header.Set("Referer", scheme+"://"+o.hostHeader()+path+"?x_padding="+padding)
	c, err := o.openH2(ctx, path, header, nil, nil)
	if err != nil {
		return nil, fmt.Errorf("XHTTP: %w", err)
	}
	return c, nil
}

// endregion

// browserUserAgent is sent on HTTP-based transports, like a browser would.
const browserUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
