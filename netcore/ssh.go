package onecore

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

// ErrUnknownHostKey means the SSH server's key hasn't been trusted yet. The
// error text holds the key's fingerprint so the app can ask the user.
type ErrUnknownHostKey struct{ Fingerprint string }

func (e *ErrUnknownHostKey) Error() string {
	return "the SSH server's key " + e.Fingerprint + " hasn't been trusted yet"
}

// sshOutbound tunnels connections through one SSH session, like `ssh -D`.
type sshOutbound struct {
	server  string
	config  *ssh.ClientConfig
	via     func(ctx context.Context, addr string) (net.Conn, error)
	mu      sync.Mutex
	client  *ssh.Client
	closed  bool
	keepalv chan struct{}
	ctx     context.Context // ends with Close
	cancel  context.CancelFunc
}

func newSSHOutbound(p *Profile, via func(ctx context.Context, addr string) (net.Conn, error)) (*sshOutbound, error) {
	var auths []ssh.AuthMethod
	if p.SSHPrivateKey != "" {
		var signer ssh.Signer
		var err error
		if p.SSHKeyPassphrase != "" {
			signer, err = ssh.ParsePrivateKeyWithPassphrase([]byte(p.SSHPrivateKey), []byte(p.SSHKeyPassphrase))
		} else {
			signer, err = ssh.ParsePrivateKey([]byte(p.SSHPrivateKey))
		}
		if err != nil {
			var missing *ssh.PassphraseMissingError
			if errors.As(err, &missing) {
				return nil, errors.New("the SSH key needs its passphrase")
			}
			return nil, fmt.Errorf("couldn't read the SSH key: %w", err)
		}
		auths = append(auths, ssh.PublicKeys(signer))
	}
	if p.Password != "" {
		pw := p.Password
		auths = append(auths, ssh.Password(pw), ssh.KeyboardInteractive(
			func(_, _ string, questions []string, _ []bool) ([]string, error) {
				answers := make([]string, len(questions))
				for i := range answers {
					answers[i] = pw
				}
				return answers, nil
			}))
	}
	pinned := p.SSHHostKey
	ctx, cancel := context.WithCancel(context.Background())
	return &sshOutbound{
		ctx: ctx, cancel: cancel,
		server: net.JoinHostPort(p.Host, fmt.Sprint(p.Port)),
		via:    via,
		config: &ssh.ClientConfig{
			User:    p.Username,
			Auth:    auths,
			Timeout: 15 * time.Second,
			HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
				fp := ssh.FingerprintSHA256(key)
				if pinned == "" || pinned != fp {
					return &ErrUnknownHostKey{Fingerprint: fp}
				}
				return nil
			},
		},
	}, nil
}

func (s *sshOutbound) connect(ctx context.Context) (*ssh.Client, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return nil, errors.New("profile closed")
	}
	if s.client != nil {
		return s.client, nil
	}
	// Close must not wait for a server that doesn't answer.
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(s.ctx, cancel)()
	conn, err := s.via(ctx, s.server)
	if err != nil {
		return nil, fmt.Errorf("couldn't reach the SSH server: %w", err)
	}
	usable := closeOnCancel(ctx, conn)
	c, chans, reqs, err := ssh.NewClientConn(conn, s.server, s.config)
	if !usable() {
		conn.Close()
		return nil, fmt.Errorf("SSH sign-in: %w", ctx.Err())
	}
	if err != nil {
		conn.Close()
		var hk *ErrUnknownHostKey
		if errors.As(err, &hk) {
			return nil, hk
		}
		return nil, fmt.Errorf("SSH sign-in failed: %w", err)
	}
	client := ssh.NewClient(c, chans, reqs)
	s.client = client
	stop := make(chan struct{})
	s.keepalv = stop
	go s.keepAlive(client, stop)
	go func() {
		client.Wait()
		s.mu.Lock()
		if s.client == client {
			s.client = nil
		}
		s.mu.Unlock()
	}()
	return client, nil
}

func (s *sshOutbound) keepAlive(c *ssh.Client, stop chan struct{}) {
	t := time.NewTicker(25 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-stop:
			return
		case <-t.C:
			done := make(chan error, 1)
			go func() {
				_, _, err := c.SendRequest("keepalive@openssh.com", true, nil)
				done <- err
			}()
			select {
			case err := <-done:
				if err != nil {
					c.Close()
					return
				}
			case <-time.After(15 * time.Second):
				c.Close()
				return
			case <-stop:
				return
			}
		}
	}
}

func (s *sshOutbound) Dial(ctx context.Context, addr string) (net.Conn, error) {
	for attempt := 0; attempt < 2; attempt++ {
		client, err := s.connect(ctx)
		if err != nil {
			return nil, err
		}
		type result struct {
			c   net.Conn
			err error
		}
		ch := make(chan result, 1)
		go func() {
			c, err := client.Dial("tcp", addr)
			ch <- result{c, err}
		}()
		select {
		case r := <-ch:
			if r.err == nil {
				return r.c, nil
			}
			var open *ssh.OpenChannelError
			if errors.As(r.err, &open) {
				return nil, fmt.Errorf("SSH server couldn't connect: %s", open.Message)
			}
			// The session died; drop it and try once more with a new one.
			s.mu.Lock()
			if s.client == client {
				s.client = nil
			}
			s.mu.Unlock()
			client.Close()
			err = r.err
			if attempt == 1 {
				return nil, err
			}
		case <-ctx.Done():
			go func() {
				if r := <-ch; r.c != nil {
					r.c.Close()
				}
			}()
			return nil, ctx.Err()
		}
	}
	return nil, errors.New("SSH connection failed")
}

func (s *sshOutbound) Close() error {
	s.cancel()
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closed = true
	if s.keepalv != nil {
		close(s.keepalv)
		s.keepalv = nil
	}
	if s.client != nil {
		err := s.client.Close()
		s.client = nil
		return err
	}
	return nil
}
