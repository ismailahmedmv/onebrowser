package onecore

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"testing"
	"time"
)

// scriptConn answers with fixed bytes and swallows what it's sent.
type scriptConn struct{ r io.Reader }

func (c scriptConn) Read(p []byte) (int, error)       { return c.r.Read(p) }
func (c scriptConn) Write(p []byte) (int, error)      { return len(p), nil }
func (c scriptConn) Close() error                     { return nil }
func (c scriptConn) LocalAddr() net.Addr              { return &net.TCPAddr{} }
func (c scriptConn) RemoteAddr() net.Addr             { return &net.TCPAddr{} }
func (c scriptConn) SetDeadline(time.Time) error      { return nil }
func (c scriptConn) SetReadDeadline(time.Time) error  { return nil }
func (c scriptConn) SetWriteDeadline(time.Time) error { return nil }

func FuzzParseLink(f *testing.F) {
	for _, s := range []string{
		"vless://" + testUUID + "@h.test:443?security=reality&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=ab&flow=xtls-rprx-vision#n",
		"vless://" + testUUID + "@h.test:443?type=grpc&serviceName=/a/b|c&security=tls&alpn=h2",
		"vless://" + testUUID + "@h.test:443?type=xhttp&path=%2Fx%3Fy&host=a%20b",
		"socks5://u:p@h:1", "ssh://u@h", "h:1:u:p", "[::1]:80", "https://h?sni=x",
	} {
		f.Add(s)
	}
	refuse := func(context.Context, string) (net.Conn, error) { return scriptConn{bytes.NewReader(nil)}, nil }
	f.Fuzz(func(t *testing.T, link string) {
		out, err := ParseLink(link)
		if err != nil {
			return
		}
		var p Profile
		if err := json.Unmarshal([]byte(out), &p); err != nil {
			t.Fatal(err)
		}
		if p.VLESS == nil {
			return
		}
		o, err := newVLESSOutbound(&p, refuse, nil)
		if err != nil {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		if c, err := o.Dial(ctx, "a.test:443"); err == nil {
			c.Close()
		}
	})
}

// FuzzVLESSReply feeds server bytes to the reply parser, with and without Vision.
func FuzzVLESSReply(f *testing.F) {
	id, _ := parseVLESSID(testUUID)
	f.Add([]byte{0, 0, 'h', 'i'}, false)
	f.Add(append(append([]byte{0, 0}, id...), 0, 0, 2, 0, 1, 'h', 'i', 0, 2, 0, 1, 0, 0, 'x', 'r', 'a', 'w'), true)
	f.Add(append(append([]byte{0, 1, 9}, id...), 1, 0, 6, 0, 0, 0x16, 3, 3, 0, 1, 2, 'z'), true)
	f.Fuzz(func(t *testing.T, reply []byte, vis bool) {
		conn := scriptConn{bytes.NewReader(reply)}
		var v *vision
		if vis {
			v = &vision{raw: conn, uuid: id, uuidToSend: id, filterLeft: 8, helloLeft: -1, padding: true, inPadding: true,
				remCmd: -1, remContent: -1, remPad: -1, readBuf: make([]byte, visionBlock+64),
				tlsIn: bytes.NewReader(nil), tlsRaw: &bytes.Buffer{}}
		}
		c := &vlessConn{Conn: conn, header: []byte{0}, vision: v}
		out, err := io.ReadAll(c)
		if err == nil && len(out) > len(reply) {
			t.Fatalf("%d bytes from %d", len(out), len(reply))
		}
		// What was learned from the reply steers the padding of what is sent.
		c.Write(reply)
		c.Write(reply)
	})
}

// FuzzVisionRoundTrip checks that padded data comes out as it went in.
func FuzzVisionRoundTrip(f *testing.F) {
	id, _ := parseVLESSID(testUUID)
	f.Add([]byte{0x16, 3, 1, 0, 1, 1, 0}, []byte{0x17, 3, 3, 0, 1, 1})
	f.Add(bytes.Repeat([]byte{0x17, 3, 3, 0, 1, 1}, 4000), []byte("x"))
	f.Fuzz(func(t *testing.T, a, b []byte) {
		var wire bytes.Buffer
		w := &vision{uuid: id, uuidToSend: append([]byte(nil), id...), filterLeft: 8, helloLeft: -1, padding: true}
		stream := writerConn{scriptConn{}, &wire}
		w.raw = stream
		for _, p := range [][]byte{a, b} {
			if err := w.write(stream, nil, p); err != nil {
				t.Fatal(err)
			}
		}
		r := &vision{uuid: id, remCmd: -1, remContent: -1, remPad: -1}
		if got, want := r.unpad(wire.Bytes()), append(append([]byte(nil), a...), b...); !bytes.Equal(got, want) {
			t.Fatalf("got %d bytes, want %d", len(got), len(want))
		}
	})
}

type writerConn struct {
	scriptConn
	w io.Writer
}

func (c writerConn) Write(p []byte) (int, error) { return c.w.Write(p) }

// FuzzRealityServer checks that settings and certificates from outside are
// refused without a crash, and never taken for the user's server.
func FuzzRealityServer(f *testing.F) {
	cert, _ := testCert(&testing.T{}, "a.test")
	f.Add("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "ab", "", cert.Certificate[0])
	f.Add("x", "zz", "AAAA", []byte{0x30, 0})
	f.Fuzz(func(t *testing.T, pbk, sid, pqv string, der []byte) {
		c, err := newRealityConfig(&VLESSConfig{PublicKey: pbk, ShortID: sid, Mldsa65Verify: pqv}, "a.test")
		if err != nil {
			return
		}
		rc := &realityConn{cfg: c, authKey: make([]byte, 32)}
		if err := rc.verify([][]byte{der}, nil); !errors.Is(err, ErrRealityNotVerified) || rc.verified {
			t.Fatalf("accepted a stranger's certificate: %v", err)
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		if _, err := realityClient(ctx, scriptConn{bytes.NewReader(der)}, c); err == nil {
			t.Fatal("handshake worked with a server that sent junk")
		}
	})
}

func FuzzGRPCReply(f *testing.F) {
	f.Add(grpcFrame([]byte("hello")))
	f.Add([]byte{0, 0, 0, 0, 2, 0x12, 0})
	f.Fuzz(func(t *testing.T, b []byte) {
		io.Copy(io.Discard, &grpcReader{r: bufio.NewReader(bytes.NewReader(b))})
	})
}

func FuzzProxyReplies(f *testing.F) {
	f.Add([]byte{5, 0, 5, 0, 0, 1, 1, 2, 3, 4, 0, 80})
	f.Add([]byte("HTTP/1.1 200 OK\r\n\r\n"))
	f.Fuzz(func(t *testing.T, b []byte) {
		socksHandshake(scriptConn{bytes.NewReader(b)}, "a.test:80", "u", "p")
		httpConnect(scriptConn{bytes.NewReader(b)}, "a.test:80", "u", "p")
	})
}

func FuzzBridgeLines(f *testing.F) {
	f.Add("Bridge snowflake 1.2.3.4:443 FP url=https://x/", `{"snowflake":1}`)
	f.Fuzz(func(t *testing.T, text, ports string) {
		lines, err := ParseBridgeLines(text)
		if err != nil {
			lines = text // whatever the app might pass
		}
		TorrcOptions("de", lines, ports)
	})
}
