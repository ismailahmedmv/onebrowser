package onecore

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"

	// Server-side transports, only needed by the tests.
	_ "github.com/xtls/xray-core/transport/internet/grpc"
	_ "github.com/xtls/xray-core/transport/internet/httpupgrade"
	_ "github.com/xtls/xray-core/transport/internet/splithttp"
	_ "github.com/xtls/xray-core/transport/internet/websocket"
)

// xrayServer starts an Xray VLESS server (the reference implementation)
// with the given stream settings, to test One Browser's client against.
func xrayServer(t *testing.T, flow string, stream map[string]any) int {
	t.Helper()
	port := freePort(t)
	cfg := map[string]any{
		"log": map[string]any{"loglevel": "none"},
		"inbounds": []any{map[string]any{
			"listen": "127.0.0.1", "port": port, "protocol": "vless",
			"settings": map[string]any{
				"clients":    []any{map[string]any{"id": testUUID, "flow": flow}},
				"decryption": "none",
			},
			"streamSettings": stream,
		}},
		"outbounds": []any{map[string]any{"protocol": "freedom"}},
	}
	b, _ := json.Marshal(cfg)
	xc, err := serial.LoadJSONConfig(bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	inst, err := core.New(xc)
	if err != nil {
		t.Fatal(err)
	}
	if err := inst.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inst.Close() })
	waitForPort(t, port)
	return port
}

func serverTLS(t *testing.T, alpn ...string) (map[string]any, *x509.CertPool) {
	cert, pool := testCert(t, "vless.test")
	keyDER, err := x509.MarshalECPrivateKey(cert.PrivateKey.(*ecdsa.PrivateKey))
	if err != nil {
		t.Fatal(err)
	}
	lines := func(typ string, der []byte) []string {
		return strings.Split(strings.TrimSpace(string(pem.EncodeToMemory(&pem.Block{Type: typ, Bytes: der}))), "\n")
	}
	s := map[string]any{"certificates": []any{map[string]any{
		"certificate": lines("CERTIFICATE", cert.Certificate[0]),
		"key":         lines("EC PRIVATE KEY", keyDER),
	}}}
	if len(alpn) > 0 {
		s["alpn"] = alpn
	}
	return s, pool
}

func serverReality(t *testing.T) (map[string]any, string) {
	cert, _ := testCert(t, "reality.test")
	cover := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "cover") }))
	cover.TLS = &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13, NextProtos: []string{"h2", "http/1.1"}}
	cover.StartTLS()
	t.Cleanup(cover.Close)
	key, _ := ecdh.X25519().GenerateKey(rand.Reader)
	return map[string]any{
		"dest":        cover.Listener.Addr().String(),
		"serverNames": []string{"reality.test"},
		"privateKey":  base64.RawURLEncoding.EncodeToString(key.Bytes()),
		"shortIds":    []string{"ab"},
	}, base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())
}

// checkThrough fetches a big HTTPS page and posts a big body through o.
func checkThrough(t *testing.T, o *vlessOutbound) {
	t.Helper()
	big := bytes.Repeat([]byte("0123456789"), 100000)
	site := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		w.Write(big)
		w.Write(body)
	}))
	defer site.Close()
	addr := strings.TrimPrefix(site.URL, "https://")
	client := &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{
		TLSClientConfig:   &tls.Config{InsecureSkipVerify: true},
		DialContext:       func(ctx context.Context, _, _ string) (net.Conn, error) { return o.Dial(ctx, addr) },
		ForceAttemptHTTP2: true,
	}}
	defer client.CloseIdleConnections()
	up := bytes.Repeat([]byte("u"), 300000)
	for i := 0; i < 2; i++ {
		resp, err := client.Post(site.URL, "x", bytes.NewReader(up))
		if err != nil {
			t.Fatalf("request %d: %v", i, err)
		}
		b, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || len(b) != len(big)+len(up) || !bytes.Equal(b[:len(big)], big) {
			t.Fatalf("request %d: got %d bytes, %v", i, len(b), err)
		}
	}
	// A plain-HTTP site too, so the inner traffic isn't TLS.
	tg := newTarget(t)
	plain := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return o.Dial(ctx, strings.TrimPrefix(tg.URL, "http://"))
		},
	}}
	if body, err := fetch(plain, tg.URL+"/plain"); err != nil || body != "hello /plain" {
		t.Fatalf("plain: %q %v", body, err)
	}
}

func TestVLESSTransports(t *testing.T) {
	via := func(ctx context.Context, a string) (net.Conn, error) {
		var d net.Dialer
		return d.DialContext(ctx, "tcp", a)
	}
	tlsH1, pool := serverTLS(t, "http/1.1")
	tlsH2, pool2 := serverTLS(t, "h2")
	tlsBoth, pool3 := serverTLS(t, "h2", "http/1.1")
	reality, pub := serverReality(t)
	cases := []struct {
		name   string
		flow   string
		stream map[string]any
		client VLESSConfig
		roots  *x509.CertPool
	}{
		{"tcp tls vision", visionFlow, map[string]any{"network": "tcp", "security": "tls", "tlsSettings": tlsH1},
			VLESSConfig{Flow: visionFlow, Security: "tls", SNI: "vless.test"}, pool},
		{"tcp none", "", map[string]any{"network": "tcp"}, VLESSConfig{}, nil},
		{"ws tls", "", map[string]any{"network": "ws", "security": "tls", "tlsSettings": tlsH1, "wsSettings": map[string]any{"path": "/ws"}},
			VLESSConfig{Network: "ws", Security: "tls", SNI: "vless.test", Path: "/ws"}, pool},
		{"ws none", "", map[string]any{"network": "ws", "wsSettings": map[string]any{"path": "/w?ed=2048"}},
			VLESSConfig{Network: "ws", Path: "/w?ed=2048"}, nil},
		{"httpupgrade tls", "", map[string]any{"network": "httpupgrade", "security": "tls", "tlsSettings": tlsH1, "httpupgradeSettings": map[string]any{"path": "/up"}},
			VLESSConfig{Network: "httpupgrade", Security: "tls", SNI: "vless.test", Path: "/up"}, pool},
		// Servers and CDNs usually speak HTTP/2 on the same port too.
		{"ws tls, h2 server", "", map[string]any{"network": "ws", "security": "tls", "tlsSettings": tlsBoth, "wsSettings": map[string]any{"path": "/ws"}},
			VLESSConfig{Network: "ws", Security: "tls", SNI: "vless.test", Path: "/ws", ALPN: "h2,http/1.1"}, pool3},
		{"grpc tls", "", map[string]any{"network": "grpc", "security": "tls", "tlsSettings": tlsH2, "grpcSettings": map[string]any{"serviceName": "svc"}},
			VLESSConfig{Network: "grpc", Security: "tls", SNI: "vless.test", ServiceName: "svc"}, pool2},
		{"grpc name with symbols", "", map[string]any{"network": "grpc", "security": "tls", "tlsSettings": tlsH2, "grpcSettings": map[string]any{"serviceName": "my svc/é"}},
			VLESSConfig{Network: "grpc", Security: "tls", SNI: "vless.test", ServiceName: "my svc/é"}, pool2},
		{"grpc reality", "", map[string]any{"network": "grpc", "security": "reality", "realitySettings": reality, "grpcSettings": map[string]any{"serviceName": "svc"}},
			VLESSConfig{Network: "grpc", Security: "reality", SNI: "reality.test", PublicKey: pub, ShortID: "ab", ServiceName: "svc"}, nil},
		{"xhttp tls", "", map[string]any{"network": "xhttp", "security": "tls", "tlsSettings": tlsH2, "xhttpSettings": map[string]any{"path": "/xh"}},
			VLESSConfig{Network: "xhttp", Security: "tls", SNI: "vless.test", Path: "/xh"}, pool2},
		{"xhttp reality", "", map[string]any{"network": "xhttp", "security": "reality", "realitySettings": reality, "xhttpSettings": map[string]any{"path": "/xh"}},
			VLESSConfig{Network: "xhttp", Security: "reality", SNI: "reality.test", PublicKey: pub, ShortID: "ab", Path: "/xh"}, nil},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			port := xrayServer(t, c.flow, c.stream)
			v := c.client
			v.UUID = testUUID
			p := &Profile{ID: "v", Kind: KindVLESS, Host: "127.0.0.1", Port: port, VLESS: &v}
			o, err := newVLESSOutbound(p, via, c.roots)
			if err != nil {
				t.Fatal(err)
			}
			checkThrough(t, o)
		})
	}
}

func TestVLESSIDs(t *testing.T) {
	id, err := parseVLESSID(testUUID)
	if err != nil || len(id) != 16 || id[0] != 0xb8 {
		t.Fatalf("%x %v", id, err)
	}
	// Short text becomes a version 5 UUID, like Xray does.
	short, err := parseVLESSID("hello")
	if err != nil || short[6]>>4 != 5 {
		t.Fatalf("%x %v", short, err)
	}
	if _, err := parseVLESSID(strings.Repeat("x", 31)); err == nil {
		t.Fatal("long text accepted")
	}
	if !isCompleteRecords([]byte{0x17, 3, 3, 0, 2, 1, 2}) || isCompleteRecords([]byte{0x17, 3, 3, 0, 5, 1}) {
		t.Fatal("record check")
	}
	if grpcPath("svc") != "/svc/Tun" || grpcPath("/a/b/Name") != "/a/b/Name" {
		t.Fatal(grpcPath("svc"), grpcPath("/a/b/Name"))
	}
}
