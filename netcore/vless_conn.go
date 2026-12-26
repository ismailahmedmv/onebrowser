package onecore

import (
	"bytes"
	"crypto/rand"
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"time"
	"unsafe"

	utls "github.com/refraction-networking/utls"
)

// A VLESS client, written for One Browser from the protocol description.
//
// Request:  version 0, user ID (16 bytes), addons (length + protobuf with
// the flow), command 1 (TCP), port, address type and address, then data.
// Response: version 0, addons (length + bytes), then data.
//
// With the flow "xtls-rprx-vision", the first packets each way are padded
// so their sizes don't give away the TLS handshake inside, and once the
// inner TLS 1.3 connection carries application data, both sides stop
// encrypting it a second time and use the TCP connection directly.

const visionFlow = "xtls-rprx-vision"

// parseVLESSID reads a user ID: a UUID, or any short text, which VLESS
// servers turn into a UUID (version 5, all-zero namespace).
func parseVLESSID(s string) ([]byte, error) {
	clean := strings.ReplaceAll(strings.TrimSpace(s), "-", "")
	if len(clean) == 32 {
		if b, err := hex.DecodeString(clean); err == nil {
			return b, nil
		}
	}
	if n := len(s); n >= 1 && n <= 30 {
		h := sha1.New()
		h.Write(make([]byte, 16))
		h.Write([]byte(s))
		id := h.Sum(nil)[:16]
		id[6] = (id[6] & 0x0f) | 0x50
		id[8] = (id[8] & 0x3f) | 0x80
		return id, nil
	}
	return nil, fmt.Errorf("the VLESS user ID isn't a UUID")
}

func vlessRequestHeader(id []byte, flow, addr string) ([]byte, error) {
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port <= 0 || port > 65535 {
		return nil, fmt.Errorf("bad port in %q", addr)
	}
	var b bytes.Buffer
	b.WriteByte(0)
	b.Write(id)
	if flow == "" {
		b.WriteByte(0)
	} else {
		// protobuf: field 1 (flow), length-delimited.
		b.WriteByte(byte(2 + len(flow)))
		b.WriteByte(0x0a)
		b.WriteByte(byte(len(flow)))
		b.WriteString(flow)
	}
	b.WriteByte(1) // TCP
	b.WriteByte(byte(port >> 8))
	b.WriteByte(byte(port))
	if ip := net.ParseIP(host); ip != nil {
		if v4 := ip.To4(); v4 != nil {
			b.WriteByte(1)
			b.Write(v4)
		} else {
			b.WriteByte(3)
			b.Write(ip.To16())
		}
	} else {
		if len(host) > 255 {
			return nil, fmt.Errorf("host name too long")
		}
		b.WriteByte(2)
		b.WriteByte(byte(len(host)))
		b.WriteString(host)
	}
	return b.Bytes(), nil
}

// vlessConn is one proxied connection. Writes send the request header
// first; reads skip the response header first.
type vlessConn struct {
	net.Conn // the stream to the server (TLS, REALITY, WebSocket, …)

	wmu        sync.Mutex
	header     []byte
	headerSent bool

	rmu      sync.Mutex
	respRead bool
	pending  []byte

	vision *vision
}

func newVLESSConn(stream net.Conn, header []byte, v *vision) *vlessConn {
	c := &vlessConn{Conn: stream, header: header, vision: v}
	// The browser usually speaks first. If it doesn't, send the header
	// alone soon, so the server can answer.
	time.AfterFunc(300*time.Millisecond, func() {
		c.wmu.Lock()
		defer c.wmu.Unlock()
		if !c.headerSent {
			c.writeLocked(nil)
		}
	})
	return c
}

func (c *vlessConn) Write(p []byte) (int, error) {
	c.wmu.Lock()
	defer c.wmu.Unlock()
	if err := c.writeLocked(p); err != nil {
		return 0, err
	}
	return len(p), nil
}

func (c *vlessConn) writeLocked(p []byte) error {
	var out []byte
	if !c.headerSent {
		out = append(out, c.header...)
		c.headerSent = true
	}
	if c.vision == nil {
		if len(out) == 0 && len(p) == 0 {
			return nil
		}
		_, err := c.Conn.Write(append(out, p...))
		return err
	}
	return c.vision.write(c.Conn, out, p)
}

func (c *vlessConn) Read(p []byte) (int, error) {
	c.rmu.Lock()
	defer c.rmu.Unlock()
	if !c.respRead {
		var head [2]byte
		if _, err := io.ReadFull(c.Conn, head[:]); err != nil {
			return 0, fmt.Errorf("the VLESS server closed the connection (wrong user ID or flow?): %w", err)
		}
		if head[0] != 0 {
			return 0, fmt.Errorf("unexpected VLESS version %d", head[0])
		}
		if head[1] > 0 {
			if _, err := io.CopyN(io.Discard, c.Conn, int64(head[1])); err != nil {
				return 0, err
			}
		}
		c.respRead = true
	}
	for len(c.pending) == 0 {
		if c.vision == nil {
			return c.Conn.Read(p)
		}
		data, err := c.vision.read(c.Conn)
		c.pending = data
		if len(data) == 0 && err != nil {
			return 0, err
		}
	}
	n := copy(p, c.pending)
	c.pending = c.pending[n:]
	return n, nil
}

func (c *vlessConn) Close() error {
	if c.vision != nil && c.vision.raw != nil {
		c.vision.raw.Close()
	}
	return c.Conn.Close()
}

// region Vision

const (
	padContinue byte = 0
	padEnd      byte = 1
	padDirect   byte = 2

	visionBlock = 8192 // the largest padded block, as servers expect
)

var (
	tlsAppData       = []byte{0x17, 0x03, 0x03}
	tlsServerHello   = []byte{0x16, 0x03, 0x03}
	tlsClientHello   = []byte{0x16, 0x03}
	tls13VersionsExt = []byte{0x00, 0x2b, 0x00, 0x02, 0x03, 0x04}
)

type vision struct {
	raw    net.Conn      // the TCP connection under the outer TLS
	tlsIn  *bytes.Reader // the outer TLS connection's unread plaintext
	tlsRaw *bytes.Buffer // and its unread network bytes

	mu         sync.Mutex
	uuid       []byte
	uuidToSend []byte
	filterLeft int
	isTLS      bool
	isTLS12    bool
	enableXTLS bool
	cipher     uint16
	helloLeft  int // bytes of the inner server hello still to look at, -1 none

	// Writing.
	padding     bool
	writeDirect bool
	goDirect    bool

	// Reading.
	inPadding  bool
	readDirect bool
	remCmd     int
	remContent int
	remPad     int
	curCmd     byte
	rawReader  io.Reader
	readBuf    []byte
}

// newVision prepares Vision for a TLS or REALITY connection.
func newVision(uuid []byte, tlsConn *utls.UConn, raw net.Conn) (*vision, error) {
	v := &vision{
		raw: raw, uuid: uuid, uuidToSend: append([]byte(nil), uuid...),
		filterLeft: 8, helloLeft: -1, padding: true, inPadding: true,
		remCmd: -1, remContent: -1, remPad: -1, readBuf: make([]byte, visionBlock+64),
	}
	// Vision hands over the outer TLS connection's buffers when it stops
	// using it, so no byte is lost. They are private fields of the TLS code.
	inner := reflect.ValueOf(tlsConn.Conn).Elem()
	in, ok1 := inner.Type().FieldByName("input")
	rawIn, ok2 := inner.Type().FieldByName("rawInput")
	if !ok1 || !ok2 || in.Type != reflect.TypeOf(bytes.Reader{}) || rawIn.Type != reflect.TypeOf(bytes.Buffer{}) {
		return nil, errors.New("this build can't use the Vision flow")
	}
	base := unsafe.Pointer(tlsConn.Conn)
	v.tlsIn = (*bytes.Reader)(unsafe.Add(base, in.Offset))
	v.tlsRaw = (*bytes.Buffer)(unsafe.Add(base, rawIn.Offset))
	return v, nil
}

func randBelow(n int) int {
	if n <= 0 {
		return 0
	}
	r, err := rand.Int(rand.Reader, big.NewInt(int64(n)))
	if err != nil {
		return 0
	}
	return int(r.Int64())
}

// padBlock wraps content as one Vision block. Long padding hides the size
// of the handshake messages.
func (v *vision) padBlock(content []byte, cmd byte, long bool) []byte {
	padLen := randBelow(256)
	if long && len(content) < 900 {
		padLen = randBelow(500) + 900 - len(content)
	}
	if max := visionBlock - 21 - len(content); padLen > max {
		padLen = max
	}
	if padLen < 0 {
		padLen = 0
	}
	out := make([]byte, 0, 21+len(content)+padLen)
	if v.uuidToSend != nil {
		out = append(out, v.uuidToSend...)
		v.uuidToSend = nil
	}
	out = append(out, cmd, byte(len(content)>>8), byte(len(content)), byte(padLen>>8), byte(padLen))
	out = append(out, content...)
	return append(out, make([]byte, padLen)...)
}

// filter looks at the inner traffic to learn whether it is TLS 1.3.
func (v *vision) filter(chunks [][]byte) {
	for _, b := range chunks {
		if v.filterLeft <= 0 {
			return
		}
		v.filterLeft--
		if len(b) >= 6 {
			if bytes.Equal(b[:3], tlsServerHello) && b[5] == 0x02 {
				v.helloLeft = (int(b[3])<<8 | int(b[4])) + 5
				v.isTLS12 = true
				v.isTLS = true
				if len(b) >= 79 && v.helloLeft >= 79 {
					sid := int(b[43])
					if len(b) >= 43+sid+3 {
						v.cipher = uint16(b[43+sid+1])<<8 | uint16(b[43+sid+2])
					}
				}
			} else if bytes.Equal(b[:2], tlsClientHello) && b[5] == 0x01 {
				v.isTLS = true
			}
		}
		if v.helloLeft > 0 {
			end := v.helloLeft
			if end > len(b) {
				end = len(b)
			}
			v.helloLeft -= len(b)
			if bytes.Contains(b[:end], tls13VersionsExt) {
				// TLS_AES_128_CCM_8_SHA256 is too weak to stop encrypting twice.
				if v.cipher != 0x1305 && v.cipher >= 0x1301 && v.cipher <= 0x1304 {
					v.enableXTLS = true
				}
				v.filterLeft = 0
				return
			} else if v.helloLeft <= 0 {
				v.filterLeft = 0
				return
			}
		}
	}
}

// isCompleteRecords reports whether b is whole TLS application data records.
func isCompleteRecords(b []byte) bool {
	for len(b) > 0 {
		if len(b) < 5 || !bytes.Equal(b[:3], tlsAppData) {
			return false
		}
		n := int(b[3])<<8 | int(b[4])
		if n == 0 || len(b) < 5+n {
			return false
		}
		b = b[5+n:]
	}
	return true
}

// splitForPadding cuts data so each piece fits a padded block, at a record
// boundary where it can.
func splitForPadding(p []byte) [][]byte {
	var out [][]byte
	for len(p) >= visionBlock-21 {
		cut := bytes.LastIndex(p[:visionBlock-21], tlsAppData)
		if cut < 21 {
			cut = visionBlock / 2
		}
		out = append(out, p[:cut])
		p = p[cut:]
	}
	if len(p) > 0 {
		out = append(out, p)
	}
	return out
}

func (v *vision) write(stream net.Conn, header, p []byte) error {
	v.mu.Lock()
	if v.goDirect {
		v.writeDirect = true
		v.goDirect = false
	}
	if v.writeDirect {
		v.mu.Unlock()
		if len(header) > 0 {
			if _, err := stream.Write(header); err != nil {
				return err
			}
		}
		if len(p) == 0 {
			return nil
		}
		_, err := v.raw.Write(p)
		return err
	}
	chunks := splitForPadding(p)
	if v.filterLeft > 0 {
		v.filter(chunks)
	}
	out := header
	switch {
	case !v.padding:
		out = append(out, p...)
	case len(p) == 0:
		// Header only: a long padding hides its size.
		out = append(out, v.padBlock(nil, padContinue, true)...)
	default:
		complete := isCompleteRecords(p)
		long := v.isTLS
		for i, b := range chunks {
			last := i == len(chunks)-1
			if v.isTLS && len(b) >= 6 && bytes.Equal(b[:3], tlsAppData) && complete {
				if v.enableXTLS {
					v.goDirect = true
				}
				cmd := padContinue
				if last {
					cmd = padEnd
					if v.enableXTLS {
						cmd = padDirect
					}
				}
				out = append(out, v.padBlock(b, cmd, true)...)
				v.padding = false
				long = false
				continue
			} else if !v.isTLS12 && v.filterLeft <= 1 {
				// Not TLS 1.2 or later: stop padding a packet early, as servers expect.
				v.padding = false
				out = append(out, v.padBlock(b, padEnd, long)...)
				for _, rest := range chunks[i+1:] {
					out = append(out, rest...)
				}
				break
			}
			cmd := padContinue
			if last && !v.padding {
				cmd = padEnd
				if v.enableXTLS {
					cmd = padDirect
				}
			}
			out = append(out, v.padBlock(b, cmd, long)...)
		}
	}
	v.mu.Unlock()
	if len(out) == 0 {
		return nil
	}
	_, err := stream.Write(out)
	return err
}

// unpad removes Vision blocks from b, keeping their content.
func (v *vision) unpad(b []byte) []byte {
	if v.remCmd == -1 && v.remContent == -1 && v.remPad == -1 {
		if len(b) >= 21 && bytes.Equal(b[:16], v.uuid) {
			b = b[16:]
			v.remCmd = 5
		} else {
			return b
		}
	}
	var out []byte
	for len(b) > 0 {
		switch {
		case v.remCmd > 0:
			x := b[0]
			b = b[1:]
			switch v.remCmd {
			case 5:
				v.curCmd = x
			case 4:
				v.remContent = int(x) << 8
			case 3:
				v.remContent |= int(x)
			case 2:
				v.remPad = int(x) << 8
			case 1:
				v.remPad |= int(x)
			}
			v.remCmd--
		case v.remContent > 0:
			n := min(v.remContent, len(b))
			out = append(out, b[:n]...)
			b = b[n:]
			v.remContent -= n
		default:
			n := min(v.remPad, len(b))
			b = b[n:]
			v.remPad -= n
		}
		if v.remCmd <= 0 && v.remContent <= 0 && v.remPad <= 0 {
			if v.curCmd == padContinue {
				v.remCmd = 5
			} else {
				v.remCmd, v.remContent, v.remPad = -1, -1, -1
				out = append(out, b...)
				return out
			}
		}
	}
	return out
}

func (v *vision) read(stream net.Conn) ([]byte, error) {
	v.mu.Lock()
	direct := v.readDirect
	v.mu.Unlock()
	if direct {
		n, err := v.rawReader.Read(v.readBuf)
		return append([]byte(nil), v.readBuf[:n]...), err
	}
	n, err := stream.Read(v.readBuf)
	data := append([]byte(nil), v.readBuf[:n]...)
	if n == 0 {
		return nil, err
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.inPadding || v.filterLeft > 0 {
		data = v.unpad(data)
		switch {
		case v.remContent > 0 || v.remPad > 0 || v.curCmd == padContinue:
			v.inPadding = true
		case v.curCmd == padEnd:
			v.inPadding = false
		case v.curCmd == padDirect:
			v.inPadding = false
			v.readDirect = true
		}
	}
	if v.filterLeft > 0 {
		v.filter([][]byte{data})
	}
	if v.readDirect {
		// The server stopped using the outer TLS: take what it already
		// buffered, then read the TCP connection itself.
		if v.tlsIn.Len() > 0 {
			rest, _ := io.ReadAll(v.tlsIn)
			data = append(data, rest...)
		}
		if v.tlsRaw.Len() > 0 {
			data = append(data, v.tlsRaw.Bytes()...)
			v.tlsRaw.Reset()
		}
		v.rawReader = v.raw
	}
	return data, err
}

// endregion
