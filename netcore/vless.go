package onecore

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net"
	"strconv"
	"strings"

	utls "github.com/refraction-networking/utls"
)

// vlessOutbound dials through the user's VLESS server with One Browser's
// own VLESS client (vless_conn.go, reality.go, vless_transports.go).
type vlessOutbound struct {
	p       *Profile
	server  string
	id      []byte
	flow    string
	network string
	via     func(ctx context.Context, addr string) (net.Conn, error)
	reality *realityConfig
	tls     *utls.Config
	fp      utls.ClientHelloID
}

func newVLESSOutbound(p *Profile, via func(context.Context, string) (net.Conn, error), roots *x509.CertPool) (*vlessOutbound, error) {
	v := p.VLESS
	if v == nil {
		return nil, fmt.Errorf("VLESS settings are missing")
	}
	id, err := parseVLESSID(v.UUID)
	if err != nil {
		return nil, err
	}
	if e := strings.ToLower(v.Encryption); e != "" && e != "none" {
		return nil, fmt.Errorf("VLESS encryption isn't supported yet; set the server's decryption to none")
	}
	o := &vlessOutbound{
		p: p, server: net.JoinHostPort(p.Host, strconv.Itoa(p.Port)), id: id, via: via,
		network: strings.ToLower(v.Network),
	}
	switch o.network {
	case "", "raw":
		o.network = "tcp"
	case "splithttp":
		o.network = "xhttp"
	}
	switch o.network {
	case "tcp", "ws", "httpupgrade", "grpc", "xhttp":
	default:
		return nil, fmt.Errorf("VLESS transport %q isn't supported", v.Network)
	}
	switch strings.ToLower(v.Flow) {
	case "":
	case visionFlow, visionFlow + "-udp443":
		if o.network != "tcp" {
			return nil, fmt.Errorf("the Vision flow only works over the tcp transport")
		}
		o.flow = visionFlow
	default:
		return nil, fmt.Errorf("VLESS flow %q isn't supported", v.Flow)
	}
	security := strings.ToLower(v.Security)
	switch security {
	case "", "none":
		if o.flow != "" {
			return nil, fmt.Errorf("the Vision flow needs tls or reality security")
		}
	case "reality":
		if o.reality, err = newRealityConfig(v, p.Host); err != nil {
			return nil, err
		}
	case "tls":
		if o.fp, err = fingerprint(v.Fingerprint); err != nil {
			return nil, err
		}
		sni := v.SNI
		if sni == "" {
			sni = p.Host
		}
		o.tls = &utls.Config{ServerName: sni, RootCAs: roots, MinVersion: tls.VersionTLS12}
		for _, proto := range strings.Split(v.ALPN, ",") {
			// h3 runs over UDP, so it can't be offered here.
			if proto = strings.TrimSpace(proto); proto != "" && proto != "h3" {
				o.tls.NextProtos = append(o.tls.NextProtos, proto)
			}
		}
	default:
		return nil, fmt.Errorf("VLESS security %q isn't supported", v.Security)
	}
	return o, nil
}

// secure connects to the server and runs TLS or REALITY. It also returns
// the TLS connection and the TCP one under it, which Vision needs. alpn is
// the protocol the transport speaks; nil offers the link's, or else what the
// copied browser offers.
func (o *vlessOutbound) secure(ctx context.Context, alpn []string) (net.Conn, *utls.UConn, net.Conn, error) {
	raw, err := o.via(ctx, o.server)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("couldn't reach the VLESS server: %w", err)
	}
	stop := closeOnCancel(ctx, raw)
	fail := func(err error) (net.Conn, *utls.UConn, net.Conn, error) {
		stop()
		raw.Close()
		return nil, nil, nil, err
	}
	switch {
	case o.reality != nil:
		rc, err := realityClient(ctx, raw, o.reality)
		if err != nil {
			return fail(fmt.Errorf("REALITY: %w", err))
		}
		if !stop() {
			return fail(ctx.Err())
		}
		return rc, rc.UConn, raw, nil
	case o.tls != nil:
		cfg := o.tls.Clone()
		if alpn == nil {
			alpn = cfg.NextProtos
		}
		// The random fingerprint reads its list here.
		cfg.NextProtos = alpn
		uc := utls.UClient(raw, cfg, o.fp)
		if len(alpn) > 0 {
			// Building the hello puts the browser's own list into cfg, so set
			// ours after it. The handshake builds the hello again.
			if err := uc.BuildHandshakeState(); err != nil {
				return fail(err)
			}
			for _, ext := range uc.Extensions {
				if a, ok := ext.(*utls.ALPNExtension); ok {
					a.AlpnProtocols = alpn
				}
			}
		}
		if err := uc.HandshakeContext(ctx); err != nil {
			return fail(fmt.Errorf("TLS: %w", err))
		}
		if !stop() {
			return fail(ctx.Err())
		}
		return uc, uc, raw, nil
	}
	if !stop() {
		return fail(ctx.Err())
	}
	return raw, nil, raw, nil
}

func (o *vlessOutbound) Dial(ctx context.Context, addr string) (net.Conn, error) {
	header, err := vlessRequestHeader(o.id, o.flow, addr)
	if err != nil {
		return nil, err
	}
	var stream net.Conn
	var v *vision
	switch o.network {
	case "tcp":
		sc, uc, raw, err := o.secure(ctx, nil)
		if err != nil {
			return nil, err
		}
		stream = sc
		if o.flow != "" {
			if uc == nil || uc.ConnectionState().Version != utls.VersionTLS13 {
				sc.Close()
				return nil, fmt.Errorf("the Vision flow needs TLS 1.3 to the server")
			}
			if v, err = newVision(o.id, uc, raw); err != nil {
				sc.Close()
				return nil, err
			}
		}
	default:
		stream, err = o.dialTransport(ctx)
		if err != nil {
			return nil, err
		}
	}
	return newVLESSConn(stream, header, v), nil
}

func (o *vlessOutbound) Close() error { return nil }
