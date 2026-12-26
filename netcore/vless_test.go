package onecore

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"

	// Server side, only needed by the test.
	_ "github.com/xtls/xray-core/app/proxyman/inbound"
	_ "github.com/xtls/xray-core/proxy/freedom"
	_ "github.com/xtls/xray-core/proxy/vless/inbound"
)

const testUUID = "b831381d-6324-4d53-ad4f-8cda48b30811"

func freePort(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// realityServer starts an Xray VLESS + Reality server that borrows the TLS
// handshake of a local site, and returns its port and public key.
func realityServer(t *testing.T, flow string) (int, string) {
	t.Helper()
	// The "real" site Reality imitates.
	cert, _ := testCert(t, "reality.test")
	cover := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "cover site")
	}))
	cover.TLS = &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13}
	cover.StartTLS()
	t.Cleanup(cover.Close)

	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	priv := base64.RawURLEncoding.EncodeToString(key.Bytes())
	pub := base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())
	port := freePort(t)
	cfg := map[string]any{
		"log": map[string]any{"loglevel": "none"},
		"inbounds": []any{map[string]any{
			"listen":   "127.0.0.1",
			"port":     port,
			"protocol": "vless",
			"settings": map[string]any{
				"clients":    []any{map[string]any{"id": testUUID, "flow": flow}},
				"decryption": "none",
			},
			"streamSettings": map[string]any{
				"network":  "tcp",
				"security": "reality",
				"realitySettings": map[string]any{
					"dest":        cover.Listener.Addr().String(),
					"serverNames": []string{"reality.test"},
					"privateKey":  priv,
					"shortIds":    []string{"", "0123abcd"},
				},
			},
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
	return port, pub
}

func TestVLESSReality(t *testing.T) {
	tg := newTarget(t)
	port, pub := realityServer(t, "xtls-rprx-vision")

	link := fmt.Sprintf("vless://%s@127.0.0.1:%d?encryption=none&flow=xtls-rprx-vision&security=reality&sni=reality.test&fp=chrome&pbk=%s&sid=0123abcd&type=tcp#My%%20server", testUUID, port, pub)
	pj, err := ParseLink(link)
	if err != nil {
		t.Fatal(err)
	}
	var p Profile
	json.Unmarshal([]byte(pj), &p)
	if p.Name != "My server" || p.VLESS.PublicKey != pub || p.VLESS.Flow != "xtls-rprx-vision" {
		t.Fatalf("parsed: %+v %+v", p, p.VLESS)
	}
	p.ID = "vless"
	wrong := p
	wv := *p.VLESS
	wv.UUID = "00000000-0000-0000-0000-000000000000"
	wrong.VLESS = &wv
	wrong.ID = "vless-wrong"

	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, p, wrong)
	_, ep := startEngine(t, cfg, nil)
	for i := 0; i < 3; i++ {
		body, err := viaSOCKS(t, ep, "vless", testToken, tg.URL+"/vless")
		if err != nil || body != "hello /vless" {
			t.Fatalf("vless %d: %q %v", i, body, err)
		}
	}
	body, err := viaHTTP(t, ep, "vless", testToken, tg.URL+"/vless-http", nil)
	if err != nil || body != "hello /vless-http" {
		t.Fatalf("vless over http proxy: %q %v", body, err)
	}
	hits := tg.hits.Load()
	if _, err := viaSOCKS(t, ep, "vless-wrong", testToken, tg.URL+"/wrong"); err == nil {
		t.Fatal("wrong user ID worked")
	}
	if tg.hits.Load() != hits {
		t.Fatal("wrong user ID reached the target")
	}
}
