package onecore

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"encoding/pem"
	"io"
	"net"
	"strconv"
	"sync/atomic"
	"testing"

	"golang.org/x/crypto/ssh"
)

// sshServer accepts the password "secret" or the given client key and opens
// direct-tcpip channels, like `ssh -D` needs.
func sshServer(t *testing.T, clientKey ssh.PublicKey) (port int, fingerprint string, logins *atomic.Int64) {
	t.Helper()
	_, hostPriv, _ := ed25519.GenerateKey(rand.Reader)
	hostSigner, err := ssh.NewSignerFromKey(hostPriv)
	if err != nil {
		t.Fatal(err)
	}
	logins = &atomic.Int64{}
	cfg := &ssh.ServerConfig{
		PasswordCallback: func(c ssh.ConnMetadata, pw []byte) (*ssh.Permissions, error) {
			if c.User() == "alice" && string(pw) == "secret" {
				logins.Add(1)
				return nil, nil
			}
			return nil, io.EOF
		},
		PublicKeyCallback: func(c ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			if clientKey != nil && string(key.Marshal()) == string(clientKey.Marshal()) {
				logins.Add(1)
				return nil, nil
			}
			return nil, io.EOF
		},
	}
	cfg.AddHostKey(hostSigner)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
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
					hostLen := binary.BigEndian.Uint32(d[:4])
					host := string(d[4 : 4+hostLen])
					port := binary.BigEndian.Uint32(d[4+hostLen : 8+hostLen])
					up, err := net.Dial("tcp", net.JoinHostPort(host, strconv.Itoa(int(port))))
					if err != nil {
						nc.Reject(ssh.ConnectionFailed, "connection refused")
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
						go func() { io.Copy(up, ch); up.(*net.TCPConn).CloseWrite() }()
						io.Copy(ch, up)
					}()
				}
			}()
		}
	}()
	return l.Addr().(*net.TCPAddr).Port, ssh.FingerprintSHA256(hostSigner.PublicKey()), logins
}

func TestSSHTunnel(t *testing.T) {
	tg := newTarget(t)
	sshPort, fp, logins := sshServer(t, nil)

	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "ssh-new", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret"},
		Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: fp},
		Profile{ID: "ssh-wrongkey", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: "SHA256:AAAA"},
		Profile{ID: "ssh-badpw", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "nope", SSHHostKey: fp},
	)
	x, port := startEngine(t, cfg, nil)
	x.traceURL = tg.URL + "/cdn-cgi/trace"

	// A server not yet trusted: nothing goes through, and the test shows its key.
	var res TestResult
	json.Unmarshal([]byte(x.TestProfile("ssh-new", 5000)), &res)
	if res.OK || res.SSHHostKey != fp {
		t.Fatalf("untrusted server: %+v (want key %s)", res, fp)
	}
	if _, err := viaSOCKS(t, port, "ssh-wrongkey", testToken, tg.URL); err == nil {
		t.Fatal("server with a changed key was used")
	}
	if logins.Load() != 0 {
		t.Fatal("password was sent to an untrusted server")
	}
	if _, err := viaSOCKS(t, port, "ssh-badpw", testToken, tg.URL); err == nil {
		t.Fatal("wrong password worked")
	}

	for i := 0; i < 5; i++ {
		body, err := viaSOCKS(t, port, "ssh", testToken, tg.URL+"/ssh")
		if err != nil || body != "hello /ssh" {
			t.Fatalf("ssh %d: %q %v", i, body, err)
		}
	}
	// One SSH session carries all the requests.
	if logins.Load() != 1 {
		t.Fatalf("want 1 sign-in, got %d", logins.Load())
	}
	json.Unmarshal([]byte(x.TestProfile("ssh", 5000)), &res)
	if !res.OK || res.Country != "DE" {
		t.Fatalf("trusted server test: %+v", res)
	}
}

func TestSSHPrivateKey(t *testing.T) {
	tg := newTarget(t)
	pub, priv, _ := ed25519.GenerateKey(rand.Reader)
	sshPub, _ := ssh.NewPublicKey(pub)
	block, err := ssh.MarshalPrivateKeyWithPassphrase(priv, "", []byte("pass phrase"))
	if err != nil {
		t.Fatal(err)
	}
	keyPEM := string(pem.EncodeToMemory(block))
	sshPort, fp, _ := sshServer(t, sshPub)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles,
		Profile{ID: "key", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "bob", SSHPrivateKey: keyPEM, SSHKeyPassphrase: "pass phrase", SSHHostKey: fp},
		Profile{ID: "nopass", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "bob", SSHPrivateKey: keyPEM, SSHHostKey: fp},
	)
	_, port := startEngine(t, cfg, nil)
	if body, err := viaSOCKS(t, port, "key", testToken, tg.URL+"/key"); err != nil || body != "hello /key" {
		t.Fatalf("%q %v", body, err)
	}
	if _, err := viaSOCKS(t, port, "nopass", testToken, tg.URL); err == nil {
		t.Fatal("key without its passphrase worked")
	}
}

func TestSSHReconnectsAfterServerDrop(t *testing.T) {
	tg := newTarget(t)
	sshPort, fp, logins := sshServer(t, nil)
	cfg := baseConfig()
	cfg.Profiles = append(cfg.Profiles, Profile{ID: "ssh", Kind: KindSSH, Host: "127.0.0.1", Port: sshPort, Username: "alice", Password: "secret", SSHHostKey: fp})
	x, port := startEngine(t, cfg, nil)
	if _, err := viaSOCKS(t, port, "ssh", testToken, tg.URL); err != nil {
		t.Fatal(err)
	}
	// Drop the session as if the network changed.
	x.e.mu.RLock()
	o := x.e.outbounds["ssh"].(*sshOutbound)
	x.e.mu.RUnlock()
	o.mu.Lock()
	o.client.Close()
	o.mu.Unlock()
	if body, err := viaSOCKS(t, port, "ssh", testToken, tg.URL+"/again"); err != nil || body != "hello /again" {
		t.Fatalf("after drop: %q %v", body, err)
	}
	if logins.Load() != 2 {
		t.Fatalf("want 2 sign-ins, got %d", logins.Load())
	}
}
