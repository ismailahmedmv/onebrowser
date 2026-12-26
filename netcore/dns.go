package onecore

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

// Resolver looks up a host name's addresses.
type Resolver interface {
	LookupIP(ctx context.Context, host string) ([]net.IP, error)
}

type systemResolver struct{}

func (systemResolver) LookupIP(ctx context.Context, host string) ([]net.IP, error) {
	addrs, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return nil, err
	}
	ips := make([]net.IP, 0, len(addrs))
	for _, a := range addrs {
		ips = append(ips, a.IP)
	}
	return sortIPv4First(ips), nil
}

// dohResolver looks names up with DNS over HTTPS (RFC 8484) and caches them.
type dohResolver struct {
	endpoint string

	mu     sync.Mutex
	client *http.Client
	cache  map[string]cacheEntry
}

type cacheEntry struct {
	ips     []net.IP
	expires time.Time
}

const (
	maxCacheEntries = 2000
	maxCacheTTL     = 10 * time.Minute
	minCacheTTL     = 30 * time.Second
)

// newDoHResolver makes a DoH resolver. bootstrap holds the server's IP
// addresses; roots is nil except in tests.
func newDoHResolver(endpoint string, bootstrap []string, roots *x509.CertPool) (*dohResolver, error) {
	u, err := url.Parse(endpoint)
	if err != nil || u.Scheme != "https" || u.Host == "" {
		return nil, fmt.Errorf("private DNS address %q is not valid", endpoint)
	}
	port := u.Port()
	if port == "" {
		port = "443"
	}
	var boot []string
	for _, b := range bootstrap {
		if ip := net.ParseIP(b); ip != nil {
			boot = append(boot, net.JoinHostPort(ip.String(), port))
		}
	}
	if len(bootstrap) > 0 && len(boot) == 0 {
		// Don't quietly ask the system's DNS instead.
		return nil, errors.New("the private DNS server's addresses are not IP addresses")
	}
	dialer := &net.Dialer{Timeout: 5 * time.Second, KeepAlive: 30 * time.Second}
	transport := &http.Transport{
		ForceAttemptHTTP2:   true,
		MaxIdleConns:        4,
		IdleConnTimeout:     90 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second,
		TLSClientConfig:     &tls.Config{ServerName: u.Hostname(), RootCAs: roots, MinVersion: tls.VersionTLS12},
		// Never use a proxy for DNS itself.
		Proxy: nil,
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if len(boot) == 0 {
				return dialer.DialContext(ctx, network, addr)
			}
			var lastErr error
			for _, b := range boot {
				c, err := dialer.DialContext(ctx, "tcp", b)
				if err == nil {
					return c, nil
				}
				lastErr = err
			}
			return nil, lastErr
		},
	}
	return &dohResolver{
		endpoint: endpoint,
		client: &http.Client{
			Transport: transport, Timeout: 8 * time.Second,
			// A redirect would send the site's name to another server, maybe
			// without encryption.
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		cache: map[string]cacheEntry{},
	}, nil
}

func (r *dohResolver) LookupIP(ctx context.Context, host string) ([]net.IP, error) {
	if ip := net.ParseIP(host); ip != nil {
		return []net.IP{ip}, nil
	}
	name := canonicalName(host)
	r.mu.Lock()
	if e, ok := r.cache[name]; ok && time.Now().Before(e.expires) {
		r.mu.Unlock()
		return e.ips, nil
	}
	r.mu.Unlock()

	type result struct {
		ips []net.IP
		ttl uint32
		err error
	}
	ch := make(chan result, 2)
	for _, t := range []dnsmessage.Type{dnsmessage.TypeA, dnsmessage.TypeAAAA} {
		go func(t dnsmessage.Type) {
			ips, ttl, err := r.query(ctx, name, t)
			ch <- result{ips, ttl, err}
		}(t)
	}
	var v4, v6 []net.IP
	var minTTL uint32 = uint32(maxCacheTTL / time.Second)
	var errs []error
	for i := 0; i < 2; i++ {
		res := <-ch
		if res.err != nil {
			errs = append(errs, res.err)
			continue
		}
		for _, ip := range res.ips {
			if ip.To4() != nil {
				v4 = append(v4, ip)
			} else {
				v6 = append(v6, ip)
			}
		}
		if len(res.ips) > 0 && res.ttl < minTTL {
			minTTL = res.ttl
		}
	}
	ips := append(v4, v6...)
	if len(ips) == 0 {
		if len(errs) > 0 {
			return nil, fmt.Errorf("private DNS couldn't look up %s: %w", host, errs[0])
		}
		return nil, fmt.Errorf("private DNS: no address for %s", host)
	}
	ttl := time.Duration(minTTL) * time.Second
	if ttl < minCacheTTL {
		ttl = minCacheTTL
	}
	r.mu.Lock()
	if len(r.cache) >= maxCacheEntries {
		r.cache = map[string]cacheEntry{}
	}
	r.cache[name] = cacheEntry{ips: ips, expires: time.Now().Add(ttl)}
	r.mu.Unlock()
	return ips, nil
}

func (r *dohResolver) query(ctx context.Context, name string, t dnsmessage.Type) ([]net.IP, uint32, error) {
	n, err := dnsmessage.NewName(name)
	if err != nil {
		return nil, 0, err
	}
	msg := dnsmessage.Message{
		// ID 0 is recommended for DoH so responses cache well (RFC 8484 4.1).
		Header:    dnsmessage.Header{RecursionDesired: true},
		Questions: []dnsmessage.Question{{Name: n, Type: t, Class: dnsmessage.ClassINET}},
	}
	packed, err := msg.Pack()
	if err != nil {
		return nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, r.endpoint, bytes.NewReader(packed))
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Content-Type", "application/dns-message")
	req.Header.Set("Accept", "application/dns-message")
	r.mu.Lock()
	client := r.client
	r.mu.Unlock()
	resp, err := client.Do(req)
	if err != nil {
		var ne net.Error
		if errors.As(err, &ne) && ne.Timeout() {
			r.reconnect(client)
		}
		return nil, 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, 0, fmt.Errorf("DNS server answered %s", resp.Status)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
	if err != nil {
		return nil, 0, err
	}
	var answer dnsmessage.Message
	if err := answer.Unpack(body); err != nil {
		return nil, 0, err
	}
	switch answer.RCode {
	case dnsmessage.RCodeSuccess:
	case dnsmessage.RCodeNameError:
		return nil, 0, errors.New("no such site")
	default:
		return nil, 0, fmt.Errorf("DNS error %v", answer.RCode)
	}
	var ips []net.IP
	var ttl uint32 = 1<<32 - 1
	for _, a := range answer.Answers {
		switch body := a.Body.(type) {
		case *dnsmessage.AResource:
			ips = append(ips, net.IP(body.A[:]))
		case *dnsmessage.AAAAResource:
			ips = append(ips, net.IP(body.AAAA[:]))
		default:
			continue
		}
		if a.Header.TTL < ttl {
			ttl = a.Header.TTL
		}
	}
	return ips, ttl, nil
}

// reconnect drops the connections of a client that got no answer. Every lookup
// shares one HTTP/2 connection, and when the phone changes network that can
// stay silent for many minutes while still counting as open.
func (r *dohResolver) reconnect(failed *http.Client) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.client != failed {
		return // another lookup already did
	}
	old := failed.Transport.(*http.Transport)
	fresh := *failed
	fresh.Transport = old.Clone()
	r.client = &fresh
	old.CloseIdleConnections()
}

func canonicalName(host string) string {
	b := []byte(host)
	for i, c := range b {
		if 'A' <= c && c <= 'Z' {
			b[i] = c + 32
		}
	}
	s := string(b)
	if len(s) == 0 || s[len(s)-1] != '.' {
		s += "."
	}
	return s
}

func sortIPv4First(ips []net.IP) []net.IP {
	out := make([]net.IP, 0, len(ips))
	for _, ip := range ips {
		if ip.To4() != nil {
			out = append(out, ip)
		}
	}
	for _, ip := range ips {
		if ip.To4() == nil {
			out = append(out, ip)
		}
	}
	return out
}

// DNSPreset is a private DNS service the app offers by name.
type DNSPreset struct {
	ID        string   `json:"id"`
	Name      string   `json:"name"`
	Detail    string   `json:"detail"`
	URL       string   `json:"url"`
	Bootstrap []string `json:"bootstrap"`
	// NeedsID is true when the user must add their own configuration ID.
	NeedsID bool `json:"needsId,omitempty"`
}

var dnsPresets = []DNSPreset{
	{ID: "cloudflare", Name: "Cloudflare", Detail: "Fast, no filtering", URL: "https://cloudflare-dns.com/dns-query", Bootstrap: []string{"1.1.1.1", "1.0.0.1", "2606:4700:4700::1111"}},
	{ID: "cloudflare-security", Name: "Cloudflare Security", Detail: "Blocks malware", URL: "https://security.cloudflare-dns.com/dns-query", Bootstrap: []string{"1.1.1.2", "1.0.0.2"}},
	{ID: "quad9", Name: "Quad9", Detail: "Blocks malware, Swiss non-profit", URL: "https://dns.quad9.net/dns-query", Bootstrap: []string{"9.9.9.9", "149.112.112.112", "2620:fe::fe"}},
	{ID: "mullvad", Name: "Mullvad", Detail: "No filtering, no logs", URL: "https://dns.mullvad.net/dns-query", Bootstrap: []string{"194.242.2.2", "2a07:e340::2"}},
	{ID: "mullvad-adblock", Name: "Mullvad Ad Blocking", Detail: "Blocks ads and trackers", URL: "https://adblock.dns.mullvad.net/dns-query", Bootstrap: []string{"194.242.2.3", "2a07:e340::3"}},
	{ID: "adguard", Name: "AdGuard", Detail: "Blocks ads and trackers", URL: "https://dns.adguard-dns.com/dns-query", Bootstrap: []string{"94.140.14.14", "94.140.15.15"}},
	{ID: "google", Name: "Google", Detail: "No filtering", URL: "https://dns.google/dns-query", Bootstrap: []string{"8.8.8.8", "8.8.4.4", "2001:4860:4860::8888"}},
	{ID: "nextdns", Name: "NextDNS", Detail: "Your own NextDNS setup", URL: "https://dns.nextdns.io/", Bootstrap: []string{"45.90.28.0", "45.90.30.0"}, NeedsID: true},
}
