package onecore

import (
	"context"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// engine is the running proxy. The exported Engine in mobile.go wraps it.
type engine struct {
	mu        sync.RWMutex
	cfg       *Config
	resolver  Resolver
	direct    *directDialer
	outbounds map[string]Outbound
	profiles  map[string]*Profile
	// routeKeys holds each profile's server settings in one string, to tell
	// whether a new config sends its traffic another way.
	routeKeys map[string]string
	// testRoots trusts extra certificates in tests (DoH and HTTPS proxies).
	testRoots *x509.CertPool

	listenMu sync.Mutex
	listener net.Listener
	conns    sync.Map     // net.Conn -> struct{}
	routed   sync.Map     // *routedConn -> struct{}
	moves    atomic.Int64 // times closeRoute was called
	closings sync.Map     // route key -> *atomic.Int64, the times it was closed
	wg       sync.WaitGroup
	closed   atomic.Bool
	ctx      context.Context // ends when the engine closes
	cancel   context.CancelFunc
	logger   func(string)

	stats sync.Map // profile id -> *profileStats
}

type profileStats struct {
	opened atomic.Int64
	failed atomic.Int64
	lastOK atomic.Int64 // unix seconds
	lastEr atomic.Value // string
}

func newEngine(cfg *Config, roots *x509.CertPool, logger func(string)) (*engine, error) {
	e := &engine{testRoots: roots, logger: logger}
	if err := e.apply(cfg); err != nil {
		return nil, err
	}
	e.ctx, e.cancel = context.WithCancel(context.Background())
	return e, nil
}

func (e *engine) log(format string, args ...any) {
	if e.logger != nil {
		e.logger(fmt.Sprintf(format, args...))
	}
}

// apply swaps in a new config. Connections already open keep going, except
// those the new config sends another way: a web view would otherwise keep
// using them, so a tab moved to Tor would go on showing the old address.
func (e *engine) apply(cfg *Config) error {
	if err := cfg.check(); err != nil {
		return err
	}
	e.mu.RLock()
	same := reflect.DeepEqual(e.cfg, cfg)
	e.mu.RUnlock()
	if same {
		return nil // the apps apply again whenever they come back on screen
	}
	var resolver Resolver = systemResolver{}
	if cfg.DNS.Mode == "doh" {
		r, err := newDoHResolver(cfg.DNS.URL, cfg.DNS.Bootstrap, e.testRoots)
		if err != nil {
			return err
		}
		resolver = r
	}
	direct := newDirectDialer(resolver, cfg.AllowLoopback)
	profiles := make(map[string]*Profile, len(cfg.Profiles))
	routeKeys := make(map[string]string, len(cfg.Profiles))
	for i := range cfg.Profiles {
		p := &cfg.Profiles[i]
		profiles[p.ID] = p
		routeKeys[p.ID] = routeKey(p)
	}
	for id, p := range torCountryProfiles {
		profiles[id] = p
		routeKeys[id] = id
	}

	e.mu.Lock()
	old, oldKeys, oldCfg := e.outbounds, e.routeKeys, e.cfg
	e.cfg = cfg
	e.resolver = resolver
	e.direct = direct
	e.profiles = profiles
	e.routeKeys = routeKeys
	// Outbounds are made when first used, so a bad server doesn't stop the rest.
	e.outbounds = map[string]Outbound{}
	for id, o := range old {
		// An unchanged SSH session stays, with the connections inside it.
		if _, ok := o.(*sshOutbound); ok && oldKeys[id] == routeKeys[id] &&
			oldCfg.AllowLoopback == cfg.AllowLoopback && reflect.DeepEqual(oldCfg.DNS, cfg.DNS) {
			e.outbounds[id] = o
			delete(old, id)
		}
	}
	e.mu.Unlock()

	for _, o := range old {
		o.Close()
	}
	if !cfg.usesTorCountry() {
		torExits.release()
	}
	e.routed.Range(func(k, _ any) bool {
		k.(*routedConn).closeIfMoved(e)
		return true
	})
	if oldCfg != nil && oldCfg.TorSocksPort != 0 && oldCfg.TorSocksPort != cfg.TorSocksPort {
		// Tor was turned off or started again: a page mustn't go on over it.
		e.closeRoute(KindTor)
	}
	return nil
}

// routeKey is everything about a profile that decides where its traffic goes.
func routeKey(p *Profile) string {
	server := *p
	server.Name, server.Bypass = "", nil
	if p.Kind != KindTor { // there it's where the traffic leaves
		server.Country = ""
	}
	b, _ := json.Marshal(server)
	return string(b)
}

// routedConn is an open connection and the route it was made for.
type routedConn struct {
	user, host string
	route      route
	close      func()
}

// closeIfMoved closes the connection if a new one would go another way.
func (r *routedConn) closeIfMoved(e *engine) bool {
	if e.currentRoute(r.user, r.host) == r.route {
		return false
	}
	r.close()
	return true
}

// closeRoute closes the open connections that go out through profile id, so
// that a web view makes new ones. "tor" stands for every Tor profile. One that
// is still being made is closed as soon as it's there: it may have started on
// the old way out.
func (e *engine) closeRoute(id string) {
	var keys []string
	e.mu.RLock()
	for pid, key := range e.routeKeys {
		if pid == id || id == KindTor && e.profiles[pid].Kind == KindTor {
			keys = append(keys, key)
		}
	}
	e.mu.RUnlock()
	if len(keys) == 0 {
		return
	}
	e.moves.Add(1) // for plain http, which isn't in routed
	for _, key := range keys {
		count, _ := e.closings.LoadOrStore(key, new(atomic.Int64))
		count.(*atomic.Int64).Add(1)
	}
	e.routed.Range(func(k, _ any) bool {
		k.(*routedConn).closeIfMoved(e)
		return true
	})
}

// route is a way out: the profile's routeKey, and how often closeRoute had
// closed it when the connection was started.
type route struct {
	key      string
	closings int64
}

// currentRoute is the route host takes now for a sign-in name.
func (e *engine) currentRoute(user, host string) route {
	r := route{key: e.currentKey(user, host)}
	if count, ok := e.closings.Load(r.key); ok {
		r.closings = count.(*atomic.Int64).Load()
	}
	return r
}

func (e *engine) currentKey(user, host string) string {
	e.mu.RLock()
	defer e.mu.RUnlock()
	id := e.resolveLocked(user)
	p := e.profiles[id]
	if p == nil {
		return "none"
	}
	target := pickRoute(e.cfg, p, host)
	if target == KindDirect {
		return KindDirect
	}
	return e.routeKeys[target]
}

// patience is how long a connection from user to host may take to open.
func (e *engine) patience(user, host string) time.Duration {
	e.mu.RLock()
	defer e.mu.RUnlock()
	if p := e.profiles[e.resolveLocked(user)]; p != nil {
		if t := e.profiles[pickRoute(e.cfg, p, host)]; t != nil && t.Kind == KindTor {
			return torDialTimeout
		}
	}
	return dialTimeout
}

// outbound returns the profile's outbound, making it on first use.
func (e *engine) outbound(ctx context.Context, id string) (Outbound, *Profile, error) {
	e.mu.RLock()
	p := e.profiles[id]
	o := e.outbounds[id]
	e.mu.RUnlock()
	if p == nil {
		return nil, nil, fmt.Errorf("unknown profile %q", id)
	}
	if o != nil {
		return o, p, nil
	}

	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed.Load() {
		return nil, nil, errors.New("engine stopped")
	}
	if o := e.outbounds[id]; o != nil {
		return o, p, nil
	}
	// The config may have changed while unlocked.
	if e.profiles[id] != p {
		return nil, nil, errors.New("profile changed, try again")
	}
	o, err := e.makeOutbound(ctx, p)
	if err != nil {
		// Don't cache failures: the server may come back.
		return nil, p, err
	}
	e.outbounds[id] = o
	return o, p, nil
}

// makeOutbound is called with e.mu held.
func (e *engine) makeOutbound(ctx context.Context, p *Profile) (Outbound, error) {
	if err := p.validate(); err != nil {
		return nil, fmt.Errorf("this server's settings aren't complete: %w", err)
	}
	direct := e.direct
	server := net.JoinHostPort(p.Host, strconv.Itoa(p.Port))
	// The user's server is reached straight out, its name looked up with
	// private DNS. It may be on their home network, but never on 127.0.0.1,
	// where Tor and this proxy listen.
	via := func(ctx context.Context, addr string) (net.Conn, error) {
		return direct.Dial(ctx, addr)
	}
	switch p.Kind {
	case KindDirect:
		return direct, nil
	case KindSOCKS5:
		return &socksOutbound{server: server, username: p.Username, password: p.Password, via: via}, nil
	case KindHTTP:
		return &httpOutbound{server: server, username: p.Username, password: p.Password, via: via}, nil
	case KindHTTPS:
		sni := p.SNI
		if sni == "" {
			sni = p.Host
		}
		return &httpOutbound{
			server: server, username: p.Username, password: p.Password, via: via,
			tls: &tls.Config{ServerName: sni, RootCAs: e.testRoots, MinVersion: tls.VersionTLS12},
		}, nil
	case KindTor:
		port := e.cfg.TorSocksPort
		if port == 0 {
			return nil, errors.New("Tor isn't running")
		}
		torAddr := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
		if country := p.torCountry(); country != "" {
			return &countryOutbound{exits: torExits, socks: torAddr, key: p.ID, country: country}, nil
		}
		// Tor keeps circuits apart by SOCKS user name (IsolateSOCKSAuth), so
		// each Tor profile gets its own circuits.
		return &socksOutbound{
			server: torAddr, username: "onebrowser-" + p.ID, password: "x",
			via: func(ctx context.Context, addr string) (net.Conn, error) {
				var d net.Dialer
				return d.DialContext(ctx, "tcp", addr)
			},
		}, nil
	case KindSSH:
		return newSSHOutbound(p, via)
	case KindVLESS:
		return newVLESSOutbound(p, via, e.testRoots)
	}
	return nil, fmt.Errorf("unknown kind %q", p.Kind)
}

// route picks the outbound for a request from profile id to host.
func (e *engine) route(ctx context.Context, id, host string) (Outbound, string, error) {
	e.mu.RLock()
	cfg := e.cfg
	direct := e.direct
	p := e.profiles[id]
	e.mu.RUnlock()
	if p == nil {
		return nil, "", fmt.Errorf("unknown profile %q", id)
	}
	if !cfg.AllowLoopback && isLoopbackHost(host) {
		return nil, "", ErrLoopback
	}
	target := pickRoute(cfg, p, host)
	if target == KindDirect {
		return direct, KindDirect, nil
	}
	o, _, err := e.outbound(ctx, target)
	return o, target, err
}

// pickRoute returns the id of the profile that traffic from p to host uses.
func pickRoute(cfg *Config, p *Profile, host string) string {
	target := p.ID
	for _, r := range cfg.Rules {
		if matchSite(host, r.Site) {
			target = r.ProfileID
			break
		}
	}
	if target == p.ID {
		for _, site := range p.Bypass {
			if matchSite(host, site) {
				return KindDirect
			}
		}
	}
	return target
}

// checkTarget splits addr and refuses anything that isn't a plain host and
// port, because outbounds put both into requests to the user's server.
func checkTarget(addr string) (string, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return "", errors.New("bad site address")
	}
	if n, err := strconv.Atoi(port); err != nil || n <= 0 || n > 65535 {
		return "", errors.New("bad port in the site address")
	}
	if host == "" || len(host) > 255 || strings.ContainsFunc(host, func(r rune) bool { return r <= ' ' || r == 0x7f }) {
		return "", errors.New("bad host in the site address")
	}
	return host, nil
}

// dial connects to addr for a web view using profile id ("app" means the
// app-wide profile at the time of the request).
func (e *engine) dial(ctx context.Context, id, addr string) (net.Conn, error) {
	e.mu.RLock()
	id = e.resolveLocked(id)
	e.mu.RUnlock()
	host, err := checkTarget(addr)
	if err != nil {
		return nil, err
	}
	if _, ok := ctx.Deadline(); !ok {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, e.patience(id, host))
		defer cancel()
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(e.ctx, cancel)()
	if e.closed.Load() {
		return nil, errors.New("engine stopped") // AfterFunc cancels a moment later
	}
	o, used, err := e.route(ctx, id, host)
	if err == nil {
		var c net.Conn
		c, err = o.Dial(ctx, addr)
		if err == nil {
			e.noteResult(used, nil)
			return c, nil
		}
		e.noteResult(used, err)
		return nil, err
	}
	e.noteResult(id, err)
	return nil, err
}

func (e *engine) noteResult(id string, err error) {
	v, _ := e.stats.LoadOrStore(id, &profileStats{})
	s := v.(*profileStats)
	if err != nil {
		s.failed.Add(1)
		s.lastEr.Store(err.Error())
		return
	}
	s.opened.Add(1)
	s.lastOK.Store(time.Now().Unix())
}

// checkAuth checks the token and returns the profile the user name stands
// for: a profile id, an alias, or "app" for the app-wide profile.
func (e *engine) checkAuth(user, pass string) (string, bool) {
	e.mu.RLock()
	defer e.mu.RUnlock()
	if subtle.ConstantTimeCompare([]byte(pass), []byte(e.cfg.Token)) != 1 {
		return "", false
	}
	user = e.resolveLocked(user)
	_, ok := e.profiles[user]
	return user, ok
}

// resolveLocked turns a sign-in name into a profile id: an alias into its
// target, and "app" into the app-wide profile (Direct when unset).
func (e *engine) resolveLocked(user string) string {
	if target, ok := e.cfg.Aliases[user]; ok {
		user = target
	}
	if user == AppUser {
		user = e.cfg.AppProfile
		if user == "" {
			user = KindDirect
		}
	}
	return user
}

func (e *engine) close() {
	if e.closed.Swap(true) {
		return
	}
	e.cancel()
	e.listenMu.Lock()
	if e.listener != nil {
		e.listener.Close()
	}
	e.listenMu.Unlock()
	e.conns.Range(func(k, _ any) bool {
		k.(net.Conn).Close()
		return true
	})
	e.wg.Wait()
	e.mu.Lock()
	for _, o := range e.outbounds {
		o.Close()
	}
	e.outbounds = map[string]Outbound{}
	e.mu.Unlock()
}
