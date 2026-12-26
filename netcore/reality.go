package onecore

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/cloudflare/circl/sign/mldsa/mldsa65"
	utls "github.com/refraction-networking/utls"
	"golang.org/x/crypto/hkdf"
)

// A REALITY client, written for One Browser from the protocol: a TLS 1.3
// handshake that looks like a visit to a real site (the SNI), where the
// session ID carries an encrypted note only the server can read, and the
// server proves itself with a certificate signed by the shared key.

// realityVersion is the client version sent to the server, which may refuse
// clients older than it wants. It matches the Xray release this is tested with.
var realityVersion = [3]byte{26, 3, 27}

// ErrRealityNotVerified means the server answered like an ordinary website:
// the address doesn't run REALITY, or someone is in the middle.
var ErrRealityNotVerified = errors.New("the server didn't prove it's your REALITY server (wrong public key, or someone in the middle)")

type realityConfig struct {
	serverName  string
	fingerprint utls.ClientHelloID
	publicKey   []byte // X25519, 32 bytes
	shortID     []byte // up to 8 bytes
	mldsa65     []byte // optional ML-DSA-65 public key
}

func newRealityConfig(v *VLESSConfig, host string) (*realityConfig, error) {
	pub, err := decodeKey(v.PublicKey)
	if err != nil || len(pub) != 32 {
		return nil, fmt.Errorf("the REALITY public key (pbk) isn't valid")
	}
	sid, err := hex.DecodeString(v.ShortID)
	if err != nil || len(sid) > 8 {
		return nil, fmt.Errorf("the REALITY short ID (sid) must be up to 16 hex digits")
	}
	fp, err := fingerprint(v.Fingerprint)
	if err != nil {
		return nil, err
	}
	c := &realityConfig{serverName: v.SNI, fingerprint: fp, publicKey: pub, shortID: sid}
	if c.serverName == "" {
		c.serverName = host
	}
	if v.Mldsa65Verify != "" {
		if c.mldsa65, err = decodeKey(v.Mldsa65Verify); err != nil {
			return nil, fmt.Errorf("the REALITY post-quantum key (pqv) isn't valid")
		}
	}
	return c, nil
}

func decodeKey(s string) ([]byte, error) {
	s = strings.TrimRight(strings.TrimSpace(s), "=")
	return base64.RawURLEncoding.DecodeString(s)
}

// fingerprint picks the browser whose TLS hello is copied.
func fingerprint(name string) (utls.ClientHelloID, error) {
	switch strings.ToLower(name) {
	case "", "chrome":
		return utls.HelloChrome_Auto, nil
	case "firefox":
		return utls.HelloFirefox_Auto, nil
	case "safari":
		return utls.HelloSafari_Auto, nil
	case "ios":
		return utls.HelloIOS_Auto, nil
	case "edge":
		return utls.HelloEdge_Auto, nil
	case "android":
		return utls.HelloAndroid_11_OkHttp, nil
	case "360":
		return utls.Hello360_Auto, nil
	case "qq":
		return utls.HelloQQ_Auto, nil
	case "random", "randomized":
		// TLS 1.3 always (utls picks it 40% of the time): REALITY and Vision
		// need it. ALPN always, because gRPC servers insist on it.
		id, weights := utls.HelloRandomizedALPN, utls.DefaultWeights
		weights.TLSVersMax_Set_VersionTLS13 = 1
		// X25519 only, always with its key. Left to chance, utls also offers
		// X25519MLKEM768 without a key, which it can't add when asked.
		weights.CurveIDs_Append_X25519 = 0
		weights.KeyShare_Append_RandomGroups = 0
		id.Weights = &weights
		return id, nil
	}
	return utls.ClientHelloID{}, fmt.Errorf("the TLS fingerprint %q isn't supported", name)
}

type realityConn struct {
	*utls.UConn
	authKey  []byte
	verified bool
	cfg      *realityConfig
}

// realityClient runs the REALITY handshake over conn.
func realityClient(ctx context.Context, conn net.Conn, cfg *realityConfig) (*realityConn, error) {
	rc := &realityConn{cfg: cfg}
	tlsCfg := &utls.Config{
		ServerName: cfg.serverName,
		// The certificate is checked below, against the shared key.
		InsecureSkipVerify:     true,
		SessionTicketsDisabled: true,
		VerifyPeerCertificate:  rc.verify,
	}
	rc.UConn = utls.UClient(conn, tlsCfg, cfg.fingerprint)
	if err := rc.BuildHandshakeState(); err != nil {
		return nil, err
	}
	hello := rc.HandshakeState.Hello
	if len(hello.Raw) < 39+32 || len(hello.SessionId) != 32 {
		return nil, fmt.Errorf("this TLS fingerprint can't carry REALITY")
	}

	// The note: version, a reserved byte, the time and the short ID.
	note := make([]byte, 32)
	copy(note, realityVersion[:])
	binary.BigEndian.PutUint32(note[4:], uint32(time.Now().Unix()))
	copy(note[8:], cfg.shortID)

	serverKey, err := ecdh.X25519().NewPublicKey(cfg.publicKey)
	if err != nil {
		return nil, fmt.Errorf("the REALITY public key isn't valid")
	}
	keys := rc.HandshakeState.State13.KeyShareKeys
	if keys == nil {
		return nil, fmt.Errorf("this TLS fingerprint doesn't do TLS 1.3")
	}
	ecdhe := keys.Ecdhe
	if ecdhe == nil {
		ecdhe = keys.MlkemEcdhe
	}
	if ecdhe == nil {
		return nil, fmt.Errorf("this TLS fingerprint doesn't do TLS 1.3")
	}
	shared, err := ecdhe.ECDH(serverKey)
	if err != nil {
		return nil, err
	}
	rc.authKey = make([]byte, 32)
	if _, err := hkdf.New(sha256.New, shared, hello.Random[:20], []byte("REALITY")).Read(rc.authKey); err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(rc.authKey)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	// The hello is the additional data, with the session ID still zero.
	for i := range hello.SessionId {
		hello.SessionId[i] = 0
	}
	copy(hello.Raw[39:], hello.SessionId)
	sealed := aead.Seal(nil, hello.Random[20:], note[:16], hello.Raw)
	copy(hello.SessionId, sealed)
	copy(hello.Raw[39:], sealed)

	if err := rc.HandshakeContext(ctx); err != nil {
		return nil, err
	}
	if !rc.verified {
		rc.Close()
		return nil, ErrRealityNotVerified
	}
	return rc, nil
}

// verify accepts only the server's temporary certificate: an Ed25519 key
// whose signature is an HMAC of the key under the shared secret.
func (rc *realityConn) verify(rawCerts [][]byte, _ [][]*x509.Certificate) error {
	if len(rawCerts) == 0 {
		return ErrRealityNotVerified
	}
	cert, err := x509.ParseCertificate(rawCerts[0])
	if err != nil {
		return ErrRealityNotVerified
	}
	pub, ok := cert.PublicKey.(ed25519.PublicKey)
	if !ok {
		return ErrRealityNotVerified
	}
	h := hmac.New(sha512.New, rc.authKey)
	h.Write(pub)
	if !hmac.Equal(h.Sum(nil), cert.Signature) {
		return ErrRealityNotVerified
	}
	if len(rc.cfg.mldsa65) > 0 {
		if len(cert.Extensions) == 0 {
			return ErrRealityNotVerified
		}
		h.Write(rc.HandshakeState.Hello.Raw)
		h.Write(rc.HandshakeState.ServerHello.Raw)
		key, err := mldsa65.Scheme().UnmarshalBinaryPublicKey(rc.cfg.mldsa65)
		if err != nil {
			return ErrRealityNotVerified
		}
		if !mldsa65.Verify(key.(*mldsa65.PublicKey), h.Sum(nil), nil, cert.Extensions[0].Value) {
			return ErrRealityNotVerified
		}
	}
	rc.verified = true
	return nil
}
