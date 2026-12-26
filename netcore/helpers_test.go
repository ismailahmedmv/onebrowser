package onecore

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/proxy"
)

const testToken = "test-token-0123456789abcdef"

// testCA makes one certificate for the given names and a pool that trusts it.
func testCert(t *testing.T, names ...string) (tls.Certificate, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(time.Now().UnixNano()),
		Subject:               pkix.Name{CommonName: names[0]},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	for _, n := range names {
		if ip := net.ParseIP(n); ip != nil {
			tmpl.IPAddresses = append(tmpl.IPAddresses, ip)
		} else {
			tmpl.DNSNames = append(tmpl.DNSNames, n)
		}
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, _ := x509.ParseCertificate(der)
	pool := x509.NewCertPool()
	pool.AddCert(cert)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key, Leaf: cert}, pool
}

// target is a web server that counts its visits.
type target struct {
	*httptest.Server
	hits atomic.Int64
}

func newTarget(t *testing.T) *target {
	tg := &target{}
	tg.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tg.hits.Add(1)
		if r.URL.Path == "/cdn-cgi/trace" {
			fmt.Fprint(w, "fl=1\nip=203.0.113.7\nloc=DE\n")
			return
		}
		fmt.Fprintf(w, "hello %s", r.URL.Path)
	}))
	t.Cleanup(tg.Close)
	return tg
}

func (tg *target) port() string {
	_, p, _ := net.SplitHostPort(tg.Listener.Addr().String())
	return p
}

func baseConfig() *Config {
	return &Config{
		Token:         testToken,
		AllowLoopback: true,
		Profiles:      []Profile{{ID: "direct", Name: "Direct", Kind: KindDirect}},
	}
}

func startEngine(t *testing.T, cfg *Config, roots *x509.CertPool) (*Engine, int) {
	t.Helper()
	x := NewEngine()
	x.roots = roots
	b, _ := json.Marshal(cfg)
	port, err := x.Start(string(b))
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	t.Cleanup(x.Stop)
	return x, port
}

// viaSOCKS fetches u through the engine's SOCKS5 side with golang.org/x/net/proxy.
func viaSOCKS(t *testing.T, port int, user, pass, u string) (string, error) {
	t.Helper()
	d, err := proxy.SOCKS5("tcp", "127.0.0.1:"+strconv.Itoa(port), &proxy.Auth{User: user, Password: pass}, proxy.Direct)
	if err != nil {
		t.Fatal(err)
	}
	client := &http.Client{
		Timeout:   10 * time.Second,
		Transport: &http.Transport{Dial: d.Dial, DisableKeepAlives: true},
	}
	return fetch(client, u)
}

// viaHTTP fetches u through the engine's HTTP proxy side with net/http.
func viaHTTP(t *testing.T, port int, user, pass, u string, roots *x509.CertPool) (string, error) {
	t.Helper()
	pu := &url.URL{Scheme: "http", Host: "127.0.0.1:" + strconv.Itoa(port)}
	if user != "" {
		pu.User = url.UserPassword(user, pass)
	}
	client := &http.Client{
		Timeout: 10 * time.Second,
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(pu),
			TLSClientConfig: &tls.Config{RootCAs: roots},
		},
	}
	return fetch(client, u)
}

func fetch(client *http.Client, u string) (string, error) {
	resp, err := client.Get(u)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 {
		return string(b), fmt.Errorf("status %s", resp.Status)
	}
	return string(b), nil
}

// fakeSocks is a small, separate SOCKS5 server (like Tor's) that records the
// user names it sees and connects anywhere.
type fakeSocks struct {
	l     net.Listener
	mu    sync.Mutex
	users []string
}

func newFakeSocks(t *testing.T) *fakeSocks {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	f := &fakeSocks{l: l}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go f.serve(c)
		}
	}()
	return f
}

func (f *fakeSocks) port() int { return f.l.Addr().(*net.TCPAddr).Port }

func (f *fakeSocks) serve(c net.Conn) {
	defer c.Close()
	buf := make([]byte, 512)
	if _, err := io.ReadFull(c, buf[:2]); err != nil {
		return
	}
	io.ReadFull(c, buf[:buf[1]])
	c.Write([]byte{5, 2})
	io.ReadFull(c, buf[:2])
	user := make([]byte, buf[1])
	io.ReadFull(c, user)
	io.ReadFull(c, buf[:1])
	io.ReadFull(c, buf[:buf[0]])
	f.mu.Lock()
	f.users = append(f.users, string(user))
	f.mu.Unlock()
	c.Write([]byte{1, 0})
	io.ReadFull(c, buf[:4])
	var host string
	switch buf[3] {
	case 1:
		io.ReadFull(c, buf[:4])
		host = net.IP(buf[:4]).String()
	case 3:
		io.ReadFull(c, buf[:1])
		n := int(buf[0])
		io.ReadFull(c, buf[:n])
		host = string(buf[:n])
	default:
		return
	}
	io.ReadFull(c, buf[:2])
	port := binary.BigEndian.Uint16(buf[:2])
	if host == "localhost" || host == "target.test" {
		host = "127.0.0.1"
	}
	up, err := net.Dial("tcp", net.JoinHostPort(host, strconv.Itoa(int(port))))
	if err != nil {
		c.Write([]byte{5, 5, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	defer up.Close()
	c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	go io.Copy(up, c)
	io.Copy(c, up)
}

func (f *fakeSocks) seen() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.users...)
}

// closedPort returns a port nothing listens on.
func closedPort(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	p := l.Addr().(*net.TCPAddr).Port
	l.Close()
	return p
}

func tlsWith(cert tls.Certificate) *tls.Config {
	return &tls.Config{Certificates: []tls.Certificate{cert}}
}

// waitForPort returns once something accepts connections on port. Xray's gRPC
// server starts listening a moment after Start returns.
func waitForPort(t *testing.T, port int) {
	t.Helper()
	waitFor(t, "a listener on port "+strconv.Itoa(port), func() bool {
		c, err := net.Dial("tcp", "127.0.0.1:"+strconv.Itoa(port))
		if err == nil {
			c.Close()
		}
		return err == nil
	})
}
