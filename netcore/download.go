package onecore

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"sync"
	"time"
)

// DownloadListener hears how a download is going. Total is -1 when the
// server didn't say.
type DownloadListener interface {
	Progress(done, total int64)
}

var downloads sync.Map // id -> context.CancelFunc

// Download fetches rawURL through the same route as a tab signed in as user
// (a profile id, a group or "app"), so a file comes through the tab's
// country, Tor or private DNS like its pages do. headersJSON is an object of
// request headers (Cookie, User-Agent, Referer). The file is written to
// destPath, and removed again if the download fails or is cancelled.
func (x *Engine) Download(id, user, rawURL, headersJSON, destPath string, l DownloadListener) error {
	x.mu.Lock()
	e := x.e
	x.mu.Unlock()
	if e == nil {
		return errors.New("engine isn't running")
	}
	e.mu.RLock()
	profile := e.resolveLocked(user)
	_, known := e.profiles[profile]
	e.mu.RUnlock()
	if !known {
		return fmt.Errorf("unknown profile %q", user)
	}
	ctx, cancel := context.WithCancel(context.Background())
	downloads.Store(id, cancel)
	defer func() {
		downloads.Delete(id)
		cancel()
	}()
	defer context.AfterFunc(e.ctx, cancel)()

	transport := &http.Transport{
		Proxy: nil,
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			return e.dial(ctx, profile, addr)
		},
		TLSClientConfig:       &tls.Config{RootCAs: x.roots},
		TLSHandshakeTimeout:   15 * time.Second,
		ResponseHeaderTimeout: 60 * time.Second,
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport: transport,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("too many redirects")
			}
			// Cookies given for a secure page never go out unencrypted.
			if via[0].URL.Scheme == "https" && req.URL.Scheme != "https" {
				req.Header.Del("Cookie")
				req.Header.Del("Authorization")
			}
			return nil
		},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return err
	}
	if req.URL.Scheme != "https" && req.URL.Scheme != "http" {
		return errors.New("only http and https downloads are supported")
	}
	if headersJSON != "" {
		var headers map[string]string
		if err := json.Unmarshal([]byte(headersJSON), &headers); err != nil {
			return fmt.Errorf("headers: %w", err)
		}
		for k, v := range headers {
			req.Header.Set(k, v)
		}
	}
	resp, err := client.Do(req)
	if err != nil {
		return errors.New(friendly(err))
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("the site answered %s", resp.Status)
	}
	f, err := os.Create(destPath)
	if err != nil {
		return err
	}
	total := resp.ContentLength
	w := &progressWriter{w: f, total: total, l: l}
	_, copyErr := io.Copy(w, resp.Body)
	closeErr := f.Close()
	if copyErr == nil {
		copyErr = closeErr
	}
	if copyErr != nil {
		os.Remove(destPath)
		if ctx.Err() != nil {
			return errors.New("cancelled")
		}
		return copyErr
	}
	if l != nil {
		l.Progress(w.done, total)
	}
	return nil
}

// CancelDownload stops a download started with that id.
func CancelDownload(id string) {
	if cancel, ok := downloads.Load(id); ok {
		cancel.(context.CancelFunc)()
	}
}

type progressWriter struct {
	w     io.Writer
	done  int64
	total int64
	l     DownloadListener
	last  time.Time
}

func (p *progressWriter) Write(b []byte) (int, error) {
	n, err := p.w.Write(b)
	p.done += int64(n)
	if p.l != nil && time.Since(p.last) > 200*time.Millisecond {
		p.last = time.Now()
		p.l.Progress(p.done, p.total)
	}
	return n, err
}
