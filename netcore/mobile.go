package onecore

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

// Version of the network engine, shown in the apps' About screens.
const Version = "0.2.0"

// EngineVersion returns Version (gomobile can't export constants of every kind).
func EngineVersion() string { return Version }

// Logger receives one line per event. Lines never hold passwords or tokens.
type Logger interface {
	Log(line string)
}

// Engine is the app's handle on the network engine. Make one with NewEngine
// and keep it for the life of the app.
type Engine struct {
	mu     sync.Mutex
	e      *engine
	logger Logger
	// For tests.
	roots    *x509.CertPool
	traceURL string
}

// NewEngine makes an engine that isn't running yet.
func NewEngine() *Engine {
	return &Engine{traceURL: "https://www.cloudflare.com/cdn-cgi/trace"}
}

// SetLogger sets where log lines go. Pass nil to stop logging.
func (x *Engine) SetLogger(l Logger) {
	x.mu.Lock()
	defer x.mu.Unlock()
	x.logger = l
}

func (x *Engine) logFunc() func(string) {
	return func(s string) {
		x.mu.Lock()
		l := x.logger
		x.mu.Unlock()
		if l != nil {
			l.Log(s)
		}
	}
}

// Start begins listening on 127.0.0.1 and returns the port. Calling it again
// while running applies the new config and checks that the port still answers,
// because iOS can take it away while the app is suspended. The port stays the
// same unless something else has it by then. With an unchanged config this is
// cheap and leaves connections alone.
func (x *Engine) Start(configJSON string) (int, error) {
	cfg, err := ParseConfig(configJSON)
	if err != nil {
		return 0, err
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.e != nil {
		if err := x.e.apply(cfg); err != nil {
			return 0, err
		}
		return x.e.ensureListening()
	}
	e, err := newEngine(cfg, x.roots, x.logFunc())
	if err != nil {
		return 0, err
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	e.serve(l)
	x.e = e
	return l.Addr().(*net.TCPAddr).Port, nil
}

// Update applies a new config without dropping the port.
func (x *Engine) Update(configJSON string) error {
	cfg, err := ParseConfig(configJSON)
	if err != nil {
		return err
	}
	x.mu.Lock()
	e := x.e
	x.mu.Unlock()
	if e == nil {
		return errors.New("engine isn't running")
	}
	return e.apply(cfg)
}

// Port returns the listening port, or 0 when stopped.
func (x *Engine) Port() int {
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.e == nil {
		return 0
	}
	return x.e.port()
}

// CloseProfileConnections closes the open connections through a profile. The
// apps call it for Tor after a new address or exit country: a web view keeps
// its connections, so sites would go on seeing the old one.
func (x *Engine) CloseProfileConnections(id string) {
	x.mu.Lock()
	e := x.e
	x.mu.Unlock()
	if e != nil {
		e.closeRoute(id)
	}
}

// Stop closes the port and every connection.
func (x *Engine) Stop() {
	x.mu.Lock()
	e := x.e
	x.e = nil
	x.mu.Unlock()
	if e != nil {
		e.close()
	}
}

// TestResult is what TestProfile returns, as JSON.
type TestResult struct {
	OK        bool   `json:"ok"`
	LatencyMs int64  `json:"latencyMs"`
	IP        string `json:"ip,omitempty"`
	Country   string `json:"country,omitempty"`
	Error     string `json:"error,omitempty"`
	// SSHHostKey is set when an SSH server's key needs the user's trust.
	SSHHostKey string `json:"sshHostKey,omitempty"`
}

// TestProfile connects through a profile and asks Cloudflare which address
// and country the site sees. It returns a TestResult as JSON.
func (x *Engine) TestProfile(id string, timeoutMs int) string {
	res := x.testProfile(id, time.Duration(timeoutMs)*time.Millisecond)
	b, _ := json.Marshal(res)
	return string(b)
}

func (x *Engine) testProfile(id string, timeout time.Duration) TestResult {
	x.mu.Lock()
	e := x.e
	x.mu.Unlock()
	if e == nil {
		return TestResult{Error: "engine isn't running"}
	}
	if timeout <= 0 {
		timeout = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	start := time.Now()
	client := &http.Client{
		Transport: &http.Transport{
			Proxy: nil,
			DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
				return e.dial(ctx, id, addr)
			},
			TLSClientConfig:   &tls.Config{RootCAs: x.roots},
			DisableKeepAlives: true,
		},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, x.traceURL, nil)
	if err != nil {
		return TestResult{Error: err.Error()}
	}
	resp, err := client.Do(req)
	if err != nil {
		var hk *ErrUnknownHostKey
		if errors.As(err, &hk) {
			return TestResult{Error: hk.Error(), SSHHostKey: hk.Fingerprint}
		}
		return TestResult{Error: friendly(err)}
	}
	defer resp.Body.Close()
	res := TestResult{OK: resp.StatusCode == http.StatusOK, LatencyMs: time.Since(start).Milliseconds()}
	if !res.OK {
		res.Error = "test site answered " + resp.Status
		return res
	}
	sc := bufio.NewScanner(resp.Body)
	for sc.Scan() {
		k, v, _ := strings.Cut(sc.Text(), "=")
		switch k {
		case "ip":
			res.IP = v
		case "loc":
			res.Country = v
		}
	}
	return res
}

// ProfileStatus returns how a profile has been doing since the last config, as
// JSON: {"opened":n,"failed":n,"lastError":"..."}.
func (x *Engine) ProfileStatus(id string) string {
	x.mu.Lock()
	e := x.e
	x.mu.Unlock()
	out := map[string]any{"opened": 0, "failed": 0}
	if e != nil {
		if v, ok := e.stats.Load(id); ok {
			s := v.(*profileStats)
			out["opened"] = s.opened.Load()
			out["failed"] = s.failed.Load()
			if msg, ok := s.lastEr.Load().(string); ok {
				out["lastError"] = msg
			}
		}
	}
	b, _ := json.Marshal(out)
	return string(b)
}

// friendly trims Go's wrapping from an error for display.
func friendly(err error) string {
	msg := err.Error()
	if strings.HasPrefix(msg, "Get \"") {
		if i := strings.Index(msg, "\": "); i > 0 {
			msg = msg[i+3:]
		}
	}
	return msg
}

// DNSPresetsJSON lists the private DNS services the app offers.
func DNSPresetsJSON() string {
	b, _ := json.Marshal(dnsPresets)
	return string(b)
}

// ValidateConfig checks the app's config JSON and returns "" or the problem.
// It also reports incomplete profiles, which Start and Update accept.
func ValidateConfig(configJSON string) string {
	c, err := ParseConfig(configJSON)
	if err == nil {
		err = c.Validate()
	}
	if err != nil {
		return err.Error()
	}
	return ""
}
