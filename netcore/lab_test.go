package onecore

import (
	"bufio"
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	_ "embed"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/apernet/quic-go"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"
	"golang.org/x/crypto/ssh"
	"golang.org/x/net/dns/dnsmessage"
)

// The lab: a throwaway internet for testing the real apps' country profiles.
// It has a proxy or server of every kind the apps support, a web site that
// says which of them a visit came through, and the DNS server for that site's
// names. Everything that arrives is written down, so a test can prove that a
// page went through its profile, and that nothing went around it.
//
// Names under lab.test lead to the lab when they're looked up directly, so a
// leak isn't a failed lookup but a visit that arrives as "direct".
//
// TestLab keeps it running for tools/tunnels/*.sh; TestLabServers checks the
// lab itself with the engine. All keys and passwords are made up at start.

//go:embed testdata/lab-probe.html
var labProbePage string

const labUser, labPassword = "alice", "made-up-secret"

type labEvent struct {
	N    int       `json:"n"`
	At   time.Time `json:"at"`
	Kind string    `json:"kind"` // http, tls, dns, doh, udp, server
	Exit string    `json:"exit,omitempty"`
	Host string    `json:"host,omitempty"`
	Path string    `json:"path,omitempty"`
	Note string    `json:"note,omitempty"`
}

// labExit is one proxy or server. It sends every connection to its own port
// of the site, which is how the site knows.
type labExit struct {
	Name    string `json:"name"`
	Country string `json:"country"`
	Link    string `json:"link"`
	Key     string `json:"key,omitempty"`     // SSH private key
	HostKey string `json:"hostKey,omitempty"` // SSH server key
	// The profile as the apps save it, for tests that can't use their screens.
	Profile *Profile `json:"profile"`

	port  int
	start func() (stop func(), err error)
	stop  func()
}

type lab struct {
	host string // where the app finds this computer
	bind string // where the servers listen
	ca   []byte // PEM
	pool *x509.CertPool
	cert tls.Certificate

	mu     sync.Mutex
	events []labEvent
	exits  []*labExit
	ports  struct{ web, tls, control int }
}

func (b *lab) note(e labEvent) {
	b.mu.Lock()
	defer b.mu.Unlock()
	e.N, e.At = len(b.events)+1, time.Now()
	b.events = append(b.events, e)
}

func (b *lab) since(n int) []labEvent {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append([]labEvent{}, b.events[min(n, len(b.events)):]...)
}

func (b *lab) exit(name string) *labExit {
	for _, x := range b.exits {
		if x.Name == name {
			return x
		}
	}
	return nil
}

// makeCerts makes a certificate authority and one certificate for every name
// the lab answers to. www.cloudflare.com is there for the apps' own Test
// button, which asks it for the address and country.
func (b *lab) makeCerts() error {
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	ca := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: "One Browser test lab"},
		NotBefore: time.Now().Add(-24 * time.Hour), NotAfter: time.Now().Add(7 * 24 * time.Hour),
		KeyUsage: x509.KeyUsageCertSign, BasicConstraintsValid: true, IsCA: true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, ca, ca, &caKey.PublicKey, caKey)
	if err != nil {
		return err
	}
	caCert, err := x509.ParseCertificate(caDER)
	if err != nil {
		return err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano() + 1), Subject: pkix.Name{CommonName: "lab.test"},
		NotBefore: time.Now().Add(-24 * time.Hour), NotAfter: time.Now().Add(7 * 24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              []string{"lab.test", "*.lab.test", "www.cloudflare.com", "localhost"},
		IPAddresses:           []net.IP{net.IPv4(127, 0, 0, 1)},
	}
	der, err := x509.CreateCertificate(rand.Reader, leaf, caCert, &key.PublicKey, caKey)
	if err != nil {
		return err
	}
	b.cert = tls.Certificate{Certificate: [][]byte{der, caDER}, PrivateKey: key}
	b.ca = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER})
	b.pool = x509.NewCertPool()
	b.pool.AddCert(caCert)
	return nil
}

// --- The site ---------------------------------------------------------------

// peeked is a connection whose first byte was looked at.
type peeked struct {
	net.Conn
	r *bufio.Reader
}

func (p peeked) Read(b []byte) (int, error) { return p.r.Read(b) }

// chanListener hands connections to an http.Server.
type chanListener struct {
	net.Listener
	conns chan net.Conn
}

func (l chanListener) Accept() (net.Conn, error) {
	c, ok := <-l.conns
	if !ok {
		return nil, net.ErrClosed
	}
	return c, nil
}

// site serves the web site on l, over http and https alike, and writes down
// each visit as coming through exit.
func (b *lab) site(l net.Listener, exit string) {
	conns := make(chan net.Conn)
	tlsConfig := &tls.Config{
		NextProtos: []string{"h2", "http/1.1"},
		GetCertificate: func(h *tls.ClientHelloInfo) (*tls.Certificate, error) {
			b.note(labEvent{Kind: "tls", Exit: exit, Host: h.ServerName})
			return &b.cert, nil
		},
	}
	protocols := new(http.Protocols)
	protocols.SetHTTP1(true)
	protocols.SetHTTP2(true)
	server := &http.Server{
		Handler:   http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { b.page(w, r, exit) }),
		Protocols: protocols,
		ErrorLog:  log.New(io.Discard, "", 0),
	}
	go server.Serve(chanListener{l, conns})
	go func() {
		defer close(conns)
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				r := bufio.NewReader(c)
				first, err := r.Peek(1)
				if err != nil {
					c.Close()
					return
				}
				var in net.Conn = peeked{c, r}
				if first[0] == 0x16 {
					t := tls.Server(in, tlsConfig)
					if t.Handshake() != nil {
						c.Close()
						return
					}
					in = t
				}
				conns <- in
			}()
		}
	}()
}

func (b *lab) page(w http.ResponseWriter, r *http.Request, exit string) {
	host, _, err := net.SplitHostPort(r.Host)
	if err != nil {
		host = r.Host
	}
	if host == "127.0.0.1" || host == "localhost" || host == b.host || host == "control.lab.test" {
		b.control(w, r)
		return
	}
	note := r.UserAgent()
	if q := r.URL.Query().Get("said"); q != "" {
		note = q
	}
	b.note(labEvent{Kind: "http", Exit: exit, Host: host, Path: r.URL.RequestURI(), Note: note})
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Cache-Control", "no-store")
	country := ""
	if x := b.exit(exit); x != nil {
		country = x.Country
	}
	switch r.URL.Path {
	case "/cdn-cgi/trace":
		fmt.Fprintf(w, "fl=1\nip=203.0.113.7\nloc=%s\n", country)
	case "/dns-query":
		b.doh(w, r)
	case "/probe":
		// Offers HTTP/3 on this name and asks for reports, which browsers send by themselves.
		id := r.URL.Query().Get("id")
		w.Header().Set("Alt-Svc", `h3=":443"; ma=3600`)
		w.Header().Set("Link", fmt.Sprintf("<https://early-%s.lab.test/>; rel=preconnect", id))
		w.Header().Set("Content-Security-Policy-Report-Only", fmt.Sprintf("img-src 'none'; report-uri https://report-%s.lab.test/csp", id))
		w.Header().Set("Content-Type", "text/html")
		io.WriteString(w, strings.NewReplacer("__ID__", id, "__EXIT__", exit, "__LAB__", b.host).Replace(labProbePage))
	case "/redirect":
		code := http.StatusFound
		if r.URL.Query().Has("post") {
			code = http.StatusTemporaryRedirect // A sent form is sent again.
		}
		http.Redirect(w, r, r.URL.Query().Get("to"), code)
	case "/file.bin":
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Disposition", `attachment; filename="file.bin"`)
		w.Write(bytes.Repeat([]byte("lab"), 1000))
	case "/sw.js":
		w.Header().Set("Content-Type", "text/javascript")
		fmt.Fprintf(w, "self.addEventListener('install', e => e.waitUntil(fetch('https://serviceworker-%s.lab.test/', {mode: 'no-cors'}).catch(() => {})));", r.URL.Query().Get("id"))
	case "/list.m3u8":
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		id := r.URL.Query().Get("id")
		fmt.Fprintf(w, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:4.0,\nhttps://segment-%s.lab.test/0.ts\n#EXT-X-ENDLIST\n", id)
	default:
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprintf(w, "<!doctype html><meta name=viewport content='width=device-width'><title>Exit %s</title><h1>Exit %s</h1><p>%s</p>", exit, exit, host)
	}
}

// control is for the tests: what happened, and turning servers off and on.
func (b *lab) control(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	switch r.URL.Path {
	case "/exits":
		json.NewEncoder(w).Encode(b.exits)
	case "/events":
		n, _ := strconv.Atoi(r.URL.Query().Get("after"))
		json.NewEncoder(w).Encode(b.since(n))
	case "/say":
		// For tests that can't write to the script's output themselves.
		fmt.Printf("SAY %s\n", r.URL.Query().Get("line"))
		io.WriteString(w, `"ok"`)
	case "/stop", "/start":
		x := b.exit(r.URL.Query().Get("exit"))
		if x == nil {
			http.Error(w, `"no such exit"`, http.StatusNotFound)
			return
		}
		b.mu.Lock()
		stop := x.stop
		x.stop = nil
		b.mu.Unlock()
		if stop != nil {
			stop()
		}
		if r.URL.Path == "/start" {
			stop, err := x.start()
			if err != nil {
				http.Error(w, strconv.Quote(err.Error()), http.StatusInternalServerError)
				return
			}
			b.mu.Lock()
			x.stop = stop
			b.mu.Unlock()
		}
		io.WriteString(w, `"ok"`)
	default:
		http.NotFound(w, r)
	}
}

// --- DNS --------------------------------------------------------------------

// answerDNS answers for lab.test. ok is false for any other name.
func (b *lab) answerDNS(query []byte, kind string) (reply []byte, ok bool) {
	var m dnsmessage.Message
	if m.Unpack(query) != nil || len(m.Questions) != 1 {
		return nil, false
	}
	q := m.Questions[0]
	name := strings.TrimSuffix(strings.ToLower(q.Name.String()), ".")
	b.note(labEvent{Kind: kind, Host: name, Note: strings.TrimPrefix(q.Type.String(), "Type")})
	if name != "lab.test" && !strings.HasSuffix(name, ".lab.test") {
		return nil, false
	}
	m.Response, m.Authoritative, m.RecursionAvailable = true, true, true
	m.Additionals = nil
	if ip := net.ParseIP(b.host).To4(); q.Type == dnsmessage.TypeA && ip != nil {
		m.Answers = []dnsmessage.Resource{{
			Header: dnsmessage.ResourceHeader{Name: q.Name, Type: q.Type, Class: q.Class, TTL: 1},
			Body:   &dnsmessage.AResource{A: [4]byte(ip)},
		}}
	}
	reply, err := m.Pack()
	return reply, err == nil
}

func (b *lab) doh(w http.ResponseWriter, r *http.Request) {
	query, _ := io.ReadAll(io.LimitReader(r.Body, 4096))
	reply, ok := b.answerDNS(query, "doh")
	if !ok {
		http.Error(w, "only lab.test", http.StatusBadRequest)
		return
	}
	w.Header().Set("Content-Type", "application/dns-message")
	w.Write(reply)
}

// serveDNS answers for lab.test and hands everything else to upstream.
func (b *lab) serveDNS(pc net.PacketConn, upstream string) {
	buf := make([]byte, 4096)
	for {
		n, from, err := pc.ReadFrom(buf)
		if err != nil {
			return
		}
		query := bytes.Clone(buf[:n])
		go func() {
			reply, ok := b.answerDNS(query, "dns")
			if !ok && upstream != "" {
				c, err := net.Dial("udp", upstream)
				if err != nil {
					return
				}
				defer c.Close()
				c.SetDeadline(time.Now().Add(5 * time.Second))
				c.Write(query)
				answer := make([]byte, 4096)
				n, err := c.Read(answer)
				if err != nil {
					return
				}
				reply = answer[:n]
			}
			if len(reply) > 0 {
				pc.WriteTo(reply, from)
			}
		}()
	}
}

// watchUDP writes down packets to ports only a leak would reach: STUN
// (WebRTC's way of finding an address) and QUIC.
func (b *lab) watchUDP(pc net.PacketConn, what string) {
	buf := make([]byte, 4096)
	hellos := map[string][]byte{}
	for {
		n, _, err := pc.ReadFrom(buf)
		if err != nil {
			return
		}
		b.note(labEvent{Kind: "udp", Exit: "direct", Host: what, Note: quicName(hellos, buf[:n])})
	}
}

var labName = regexp.MustCompile(`[a-z0-9.-]+\.lab\.test`)

// quicName is the site a QUIC connection's first packets are for, "" if they
// don't say (yet). hellos keeps what came before. Their keys come from the packet itself (RFC 9001, 5.2).
func quicName(hellos map[string][]byte, packet []byte) string {
	b := packet
	if len(b) < 7 || b[0]&0xf0 != 0xc0 || binary.BigEndian.Uint32(b[1:]) != 1 {
		return ""
	}
	at := 5
	field := func(n int) []byte { // nil if it's cut off
		if n < 0 || at+n > len(b) {
			at = len(b) + 1
			return nil
		}
		at += n
		return b[at-n : at]
	}
	number := func() int {
		first := field(1)
		if first == nil {
			return -1
		}
		v := int(first[0] & 0x3f)
		for _, x := range field(1<<(first[0]>>6) - 1) {
			v = v<<8 | int(x)
		}
		return v
	}
	short := func() []byte {
		if n := field(1); n != nil {
			return field(int(n[0]))
		}
		return nil
	}
	id := short()
	short()         // the sender's id
	field(number()) // a token
	length := number()
	if at+20 > len(b) || length < 20 || at+length > len(b) {
		return ""
	}
	secret, _ := hkdf.Extract(sha256.New, id, []byte("\x38\x76\x2c\xf7\xf5\x59\x34\xb3\x4d\x17\x9a\xe6\xa4\xc8\x0c\xad\xcc\xbb\x7f\x0a"))
	derive := func(from []byte, label string, n int) []byte {
		label = "tls13 " + label
		key, _ := hkdf.Expand(sha256.New, from, string([]byte{0, byte(n), byte(len(label))})+label+"\x00", n)
		return key
	}
	secret = derive(secret, "client in", 32)
	hide, _ := aes.NewCipher(derive(secret, "quic hp", 16))
	mask := make([]byte, 16)
	hide.Encrypt(mask, b[at+4:at+20])
	head := bytes.Clone(b[:at+4])
	head[0] ^= mask[0] & 0x0f
	size := int(head[0]&3) + 1
	nonce := derive(secret, "quic iv", 12)
	for i := range size {
		head[at+i] ^= mask[1+i]
		nonce[12-size+i] ^= head[at+i]
	}
	block, _ := aes.NewCipher(derive(secret, "quic key", 16))
	open, _ := cipher.NewGCM(block)
	text, err := open.Open(nil, nonce, b[at+size:at+length], head[:at+size])
	if err != nil {
		return ""
	}
	// The name can be split over several frames, and even packets.
	hello := hellos[string(id)]
	b, at = text, 0
	for at < len(b) {
		if kind := number(); kind != 6 {
			if kind > 1 {
				break
			}
			continue // padding or a ping
		}
		from := number()
		part := field(number())
		if from < 0 || from > 1<<16 || part == nil {
			break
		}
		if more := from + len(part) - len(hello); more > 0 {
			hello = append(hello, make([]byte, more)...)
		}
		copy(hello[from:], part)
	}
	hellos[string(id)] = hello
	return string(labName.Find(hello))
}

func TestQUICName(t *testing.T) {
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	go quic.DialAddr(ctx, pc.LocalAddr().String(), &tls.Config{ServerName: "probe-1.lab.test", NextProtos: []string{"h3"}}, nil)
	pc.SetReadDeadline(time.Now().Add(5 * time.Second))
	buf := make([]byte, 4096)
	hellos := map[string][]byte{}
	for {
		n, _, err := pc.ReadFrom(buf)
		if err != nil {
			t.Fatal("no packet named the site")
		}
		if quicName(hellos, buf[:n]) == "probe-1.lab.test" {
			return
		}
	}
}

// --- Servers ----------------------------------------------------------------

func relay(a, b net.Conn) {
	defer a.Close()
	defer b.Close()
	go func() { io.Copy(a, b); closeWrite(a) }()
	io.Copy(b, a)
}

// listenAgain listens on a fixed port and closes its connections when stopped.
func listenAgain(addr string, serve func(net.Conn)) (func(), error) {
	l, err := net.Listen("tcp", addr)
	if err != nil {
		return nil, err
	}
	var conns sync.Map
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			conns.Store(c, nil)
			go func() {
				defer conns.Delete(c)
				serve(c)
			}()
		}
	}()
	return func() {
		l.Close()
		conns.Range(func(c, _ any) bool { c.(net.Conn).Close(); return true })
	}, nil
}

// asked writes down what a server was asked to reach.
func (b *lab) asked(exit, addr string) {
	host, _, _ := net.SplitHostPort(addr)
	b.note(labEvent{Kind: "server", Exit: exit, Host: host})
}

func (b *lab) serveSOCKS(c net.Conn, exit, site string) {
	defer c.Close()
	r := bufio.NewReader(c)
	read := func(n int) []byte {
		p := make([]byte, n)
		if _, err := io.ReadFull(r, p); err != nil {
			return make([]byte, n)
		}
		return p
	}
	read(int(read(2)[1]))
	c.Write([]byte{5, 2})
	user := string(read(int(read(2)[1])))
	password := string(read(int(read(1)[0])))
	if user != labUser || password != labPassword {
		c.Write([]byte{1, 1})
		return
	}
	c.Write([]byte{1, 0})
	var host string
	switch read(4)[3] {
	case 1:
		host = net.IP(read(4)).String()
	case 3:
		host = string(read(int(read(1)[0])))
	case 4:
		host = net.IP(read(16)).String()
	}
	port := binary.BigEndian.Uint16(read(2))
	b.asked(exit, net.JoinHostPort(host, strconv.Itoa(int(port))))
	up, err := net.Dial("tcp", site)
	if err != nil {
		return
	}
	c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	relay(peeked{c, r}, up)
}

func (b *lab) serveHTTPProxy(c net.Conn, exit, site string) {
	defer c.Close()
	r := bufio.NewReader(c)
	req, err := http.ReadRequest(r)
	if err != nil {
		return
	}
	want := "Basic " + base64.StdEncoding.EncodeToString([]byte(labUser+":"+labPassword))
	if req.Header.Get("Proxy-Authorization") != want || req.Method != http.MethodConnect {
		io.WriteString(c, "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n")
		return
	}
	b.asked(exit, req.Host)
	up, err := net.Dial("tcp", site)
	if err != nil {
		return
	}
	io.WriteString(c, "HTTP/1.1 200 OK\r\n\r\n")
	relay(peeked{c, r}, up)
}

func (b *lab) serveSSH(c net.Conn, cfg *ssh.ServerConfig, exit, site string) {
	_, chans, reqs, err := ssh.NewServerConn(c, cfg)
	if err != nil {
		c.Close()
		return
	}
	go func() {
		for r := range reqs {
			if r.WantReply {
				r.Reply(true, nil)
			}
		}
	}()
	for nc := range chans {
		if nc.ChannelType() != "direct-tcpip" {
			nc.Reject(ssh.UnknownChannelType, "no")
			continue
		}
		d := nc.ExtraData()
		n := binary.BigEndian.Uint32(d[:4])
		b.asked(exit, net.JoinHostPort(string(d[4:4+n]), "0"))
		up, err := net.Dial("tcp", site)
		if err != nil {
			nc.Reject(ssh.ConnectionFailed, "refused")
			continue
		}
		ch, creqs, err := nc.Accept()
		if err != nil {
			up.Close()
			continue
		}
		go ssh.DiscardRequests(creqs)
		go func() {
			defer ch.Close()
			defer up.Close()
			go func() { io.Copy(up, ch); closeWrite(up) }()
			io.Copy(ch, up)
		}()
	}
}

func startXray(bind string, port int, flow string, stream map[string]any, site string) (func(), error) {
	raw, err := json.Marshal(map[string]any{
		"log": map[string]any{"loglevel": "none"},
		"inbounds": []any{map[string]any{
			"listen": bind, "port": port, "protocol": "vless",
			"settings": map[string]any{
				"clients": []any{map[string]any{"id": testUUID, "flow": flow}}, "decryption": "none",
			},
			"streamSettings": stream,
		}},
		"outbounds": []any{map[string]any{"protocol": "freedom", "settings": map[string]any{"redirect": site}}},
	})
	if err != nil {
		return nil, err
	}
	cfg, err := serial.LoadJSONConfig(bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	x, err := core.New(cfg)
	if err != nil {
		return nil, err
	}
	if err := x.Start(); err != nil {
		return nil, err
	}
	return func() { x.Close() }, nil
}

// startLab starts everything. host is this computer's address for the app.
func startLab(host, bind string, webPort, tlsPort, controlPort int) (*lab, error) {
	b := &lab{host: host, bind: bind}
	if err := b.makeCerts(); err != nil {
		return nil, err
	}
	for _, port := range []*int{&webPort, &tlsPort, &controlPort} {
		l, err := net.Listen("tcp", net.JoinHostPort(bind, strconv.Itoa(*port)))
		if err != nil {
			return nil, err
		}
		*port = l.Addr().(*net.TCPAddr).Port
		b.site(l, "direct")
	}
	b.ports.web, b.ports.tls, b.ports.control = webPort, tlsPort, controlPort

	// Each exit's own way into the site.
	add := func(name, country string, link func(port int) string, start func(port int, site string) (func(), error)) (*labExit, error) {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			return nil, err
		}
		b.site(l, name)
		free, err := net.Listen("tcp", net.JoinHostPort(bind, "0"))
		if err != nil {
			return nil, err
		}
		port := free.Addr().(*net.TCPAddr).Port
		free.Close()
		x := &labExit{Name: name, Country: country, Link: link(port) + "#" + name, port: port}
		x.start = func() (func(), error) { return start(port, l.Addr().String()) }
		if x.stop, err = x.start(); err != nil {
			return nil, fmt.Errorf("%s: %w", name, err)
		}
		b.exits = append(b.exits, x)
		return x, nil
	}
	at := func(port int) string { return net.JoinHostPort(bind, strconv.Itoa(port)) }
	simple := func(scheme, query string) func(int) string {
		return func(port int) string {
			return fmt.Sprintf("%s://%s:%s@%s:%d%s", scheme, labUser, labPassword, host, port, query)
		}
	}
	var errs []error
	keep := func(_ *labExit, err error) { errs = append(errs, err) }

	keep(add("lab-socks5", "DE", simple("socks5", ""), func(port int, site string) (func(), error) {
		return listenAgain(at(port), func(c net.Conn) { b.serveSOCKS(c, "lab-socks5", site) })
	}))
	keep(add("lab-http", "NL", simple("http", ""), func(port int, site string) (func(), error) {
		return listenAgain(at(port), func(c net.Conn) { b.serveHTTPProxy(c, "lab-http", site) })
	}))
	keep(add("lab-https", "SE", simple("https", "?sni=proxy.lab.test"), func(port int, site string) (func(), error) {
		cfg := &tls.Config{Certificates: []tls.Certificate{b.cert}}
		return listenAgain(at(port), func(c net.Conn) { b.serveHTTPProxy(tls.Server(c, cfg), "lab-https", site) })
	}))

	// SSH, with a password and with a key.
	_, hostKey, _ := ed25519.GenerateKey(rand.Reader)
	hostSigner, err := ssh.NewSignerFromKey(hostKey)
	if err != nil {
		return nil, err
	}
	clientPublic, clientPrivate, _ := ed25519.GenerateKey(rand.Reader)
	block, err := ssh.MarshalPrivateKey(clientPrivate, "")
	if err != nil {
		return nil, err
	}
	trusted, err := ssh.NewPublicKey(clientPublic)
	if err != nil {
		return nil, err
	}
	sshServer := func(name string, cfg *ssh.ServerConfig) func(int, string) (func(), error) {
		cfg.AddHostKey(hostSigner)
		return func(port int, site string) (func(), error) {
			return listenAgain(at(port), func(c net.Conn) { b.serveSSH(c, cfg, name, site) })
		}
	}
	x, err := add("lab-ssh", "CH", simple("ssh", ""), sshServer("lab-ssh", &ssh.ServerConfig{
		PasswordCallback: func(c ssh.ConnMetadata, pw []byte) (*ssh.Permissions, error) {
			if c.User() != labUser || string(pw) != labPassword {
				return nil, errors.New("no")
			}
			return nil, nil
		}}))
	if err != nil {
		return nil, err
	}
	x.HostKey = ssh.FingerprintSHA256(hostSigner.PublicKey())
	x, err = add("lab-ssh-key", "NO", func(port int) string { return fmt.Sprintf("ssh://%s@%s:%d", labUser, host, port) },
		sshServer("lab-ssh-key", &ssh.ServerConfig{
			PublicKeyCallback: func(c ssh.ConnMetadata, k ssh.PublicKey) (*ssh.Permissions, error) {
				if c.User() != labUser || !bytes.Equal(k.Marshal(), trusted.Marshal()) {
					return nil, errors.New("no")
				}
				return nil, nil
			}}))
	if err != nil {
		return nil, err
	}
	x.HostKey, x.Key = ssh.FingerprintSHA256(hostSigner.PublicKey()), string(pem.EncodeToMemory(block))

	// VLESS, served by Xray.
	keyDER, err := x509.MarshalECPrivateKey(b.cert.PrivateKey.(*ecdsa.PrivateKey))
	if err != nil {
		return nil, err
	}
	lines := func(typ string, der []byte) []string {
		return strings.Split(strings.TrimSpace(string(pem.EncodeToMemory(&pem.Block{Type: typ, Bytes: der}))), "\n")
	}
	tlsSettings := func(alpn string) map[string]any {
		return map[string]any{"alpn": []string{alpn}, "certificates": []any{map[string]any{
			"certificate": lines("CERTIFICATE", b.cert.Certificate[0]), "key": lines("EC PRIVATE KEY", keyDER)}}}
	}
	cover, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{
		Certificates: []tls.Certificate{b.cert}, MinVersion: tls.VersionTLS13, NextProtos: []string{"h2", "http/1.1"}})
	if err != nil {
		return nil, err
	}
	go (&http.Server{
		Handler:  http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, "cover") }),
		ErrorLog: log.New(io.Discard, "", 0),
	}).Serve(cover)
	realityKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	reality := map[string]any{
		"dest": cover.Addr().String(), "serverNames": []string{"cover.lab.test"},
		"privateKey": base64.RawURLEncoding.EncodeToString(realityKey.Bytes()), "shortIds": []string{"0123abcd"},
	}
	overTLS := url.Values{"security": {"tls"}, "sni": {"vless.lab.test"}}
	overReality := url.Values{"security": {"reality"}, "sni": {"cover.lab.test"}, "fp": {"chrome"}, "sid": {"0123abcd"},
		"pbk": {base64.RawURLEncoding.EncodeToString(realityKey.PublicKey().Bytes())}}
	for _, v := range []struct {
		name, country, flow, network, alpn string
		security                           url.Values
		settings                           map[string]any
		query                              url.Values
	}{
		{"lab-tcp-tls", "FR", visionFlow, "tcp", "http/1.1", overTLS, nil, nil},
		{"lab-tcp-reality", "GB", visionFlow, "tcp", "", overReality, nil, nil},
		{"lab-ws-tls", "US", "", "ws", "http/1.1", overTLS, map[string]any{"path": "/ws"}, url.Values{"path": {"/ws"}}},
		{"lab-httpupgrade-tls", "JP", "", "httpupgrade", "http/1.1", overTLS, map[string]any{"path": "/up"}, url.Values{"path": {"/up"}}},
		{"lab-grpc-tls", "SG", "", "grpc", "h2", overTLS, map[string]any{"serviceName": "svc"}, url.Values{"serviceName": {"svc"}}},
		{"lab-grpc-reality", "AU", "", "grpc", "", overReality, map[string]any{"serviceName": "svc"}, url.Values{"serviceName": {"svc"}}},
		{"lab-xhttp-tls", "CA", "", "xhttp", "h2", overTLS, map[string]any{"path": "/xh"}, url.Values{"path": {"/xh"}}},
		{"lab-xhttp-reality", "ES", "", "xhttp", "", overReality, map[string]any{"path": "/xh"}, url.Values{"path": {"/xh"}}},
	} {
		stream := map[string]any{"network": v.network, "security": v.security.Get("security")}
		if stream["security"] == "tls" {
			stream["tlsSettings"] = tlsSettings(v.alpn)
		} else {
			stream["realitySettings"] = reality
		}
		if v.settings != nil {
			stream[v.network+"Settings"] = v.settings
		}
		q := url.Values{"encryption": {"none"}, "type": {v.network}}
		if v.flow != "" {
			q.Set("flow", v.flow)
		}
		for _, more := range []url.Values{v.security, v.query} {
			for k := range more {
				q.Set(k, more.Get(k))
			}
		}
		keep(add(v.name, v.country,
			func(port int) string { return fmt.Sprintf("vless://%s@%s:%d?%s", testUUID, host, port, q.Encode()) },
			func(port int, site string) (func(), error) { return startXray(bind, port, v.flow, stream, site) }))
	}
	for _, x := range b.exits {
		p, err := parseLink(x.Link)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", x.Name, err)
		}
		p.ID, p.SSHPrivateKey, p.SSHHostKey = x.Name, x.Key, x.HostKey
		x.Profile = p
	}
	return b, errors.Join(errs...)
}

// TestLab runs the lab until it's stopped. The scripts in tools/tunnels start
// it; LAB_HOST is this computer's address as the app sees it, LAB_BIND the one
// to listen on.
func TestLab(t *testing.T) {
	dir := os.Getenv("LAB_DIR")
	if dir == "" {
		t.Skip("started by the scripts in tools/tunnels")
	}
	bind := os.Getenv("LAB_BIND")
	b, err := startLab(os.Getenv("LAB_HOST"), bind, 80, 443, 8900)
	if err != nil {
		t.Fatal(err)
	}
	dns, err := net.ListenPacket("udp", os.Getenv("LAB_DNS"))
	if err != nil {
		t.Fatal(err)
	}
	go b.serveDNS(dns, os.Getenv("LAB_UPSTREAM_DNS"))
	for port, what := range map[string]string{"3478": "stun", "443": "quic"} {
		pc, err := net.ListenPacket("udp", net.JoinHostPort(bind, port))
		if err != nil {
			t.Fatal(err)
		}
		go b.watchUDP(pc, what)
	}
	if err := os.WriteFile(filepath.Join(dir, "ca.pem"), b.ca, 0o644); err != nil {
		t.Fatal(err)
	}
	// Written last: the scripts wait for it.
	if err := os.WriteFile(filepath.Join(dir, "ready"), []byte("ok"), 0o644); err != nil {
		t.Fatal(err)
	}
	select {}
}

// TestLabServers visits the lab's site through each of its servers with the
// engine, set up from the same links the apps are given.
func TestLabServers(t *testing.T) {
	b, err := startLab("127.0.0.1", "127.0.0.1", 0, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		for _, x := range b.exits {
			if x.stop != nil {
				x.stop()
			}
		}
	})
	cfg := baseConfig()
	for _, x := range b.exits {
		p, err := parseLink(x.Link)
		if err != nil {
			t.Fatalf("%s: %v", x.Name, err)
		}
		if p.Name != x.Name {
			t.Errorf("%s: the link's name came out as %q", x.Name, p.Name)
		}
		p.ID, p.SSHHostKey, p.SSHPrivateKey = x.Name, x.HostKey, x.Key
		cfg.Profiles = append(cfg.Profiles, *p)
	}
	e, port := startEngine(t, cfg, b.pool)
	control := fmt.Sprintf("http://127.0.0.1:%d", b.ports.control)
	for _, x := range b.exits {
		waitForPort(t, x.port)
		for _, scheme := range []string{"http", "https"} {
			before := len(b.since(0))
			body, err := viaHTTP(t, port, x.Name, testToken, scheme+"://shop.lab.test/"+x.Name, b.pool)
			if err != nil || !strings.Contains(body, "Exit "+x.Name+"<") {
				t.Errorf("%s over %s: %v %q", x.Name, scheme, err, body)
			}
			for _, seen := range b.since(before) {
				if seen.Exit != x.Name || seen.Host != "shop.lab.test" {
					t.Errorf("%s over %s: %+v", x.Name, scheme, seen)
				}
			}
		}
		var res TestResult
		json.Unmarshal([]byte(e.TestProfile(x.Name, 5000)), &res)
		if !res.OK || res.Country != x.Country {
			t.Errorf("%s: Test Connection says %+v", x.Name, res)
		}
		// Off means off, and on again works without touching the profile.
		if _, err := fetch(http.DefaultClient, control+"/stop?exit="+x.Name); err != nil {
			t.Fatal(err)
		}
		before := len(b.since(0))
		if body, err := viaHTTP(t, port, x.Name, testToken, "https://shop.lab.test/off", b.pool); err == nil {
			t.Errorf("%s is off, but answered %q", x.Name, body)
		}
		if seen := b.since(before); len(seen) > 0 {
			t.Errorf("%s is off, but the site saw %+v", x.Name, seen)
		}
		if _, err := fetch(http.DefaultClient, control+"/start?exit="+x.Name); err != nil {
			t.Fatal(err)
		}
		waitForPort(t, x.port)
		if _, err := viaHTTP(t, port, x.Name, testToken, "https://shop.lab.test/again", b.pool); err != nil {
			t.Errorf("%s, on again: %v", x.Name, err)
		}
	}
}
