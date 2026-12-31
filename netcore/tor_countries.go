package onecore

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"net"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Tor profiles with a country of their own, several at the same time.
//
// Tor's ExitNodes setting holds for all of Tor. So for these profiles the
// engine makes the circuits itself over Tor's control port and says which
// stream goes on which: while there is such a profile, Tor leaves every new
// stream for the engine to place (__LeaveStreamsUnattached). Streams of
// other Tor profiles are handed straight back, and Tor treats them as always.
//
// Tor still picks the first two relays: the engine takes them from a circuit
// Tor made, so the entry guards (or bridges) stay the ones Tor protects the
// person with. Only the exit is chosen here, by bandwidth as Tor does, among
// the exits Tor's own country file puts in the country.
//
// That file is wrong for some exits, so the engine also asks which country sites
// see (exit_check.go), and takes another exit when it's a different one.
//
// It fails closed. A stream is only ever placed on a circuit that ends in its
// country, a connection is given to the web view only after Tor has said that
// this is the circuit it used, and with no such exit the page doesn't open.
// If this control connection drops, Tor leaves streams waiting, so nothing
// goes out another way, and the engine connects again.

const (
	// circuitLife is how long new connections join a circuit, as Tor's
	// MaxCircuitDirtiness.
	circuitLife = 10 * time.Minute
	// relayListLife is how long the list of exits is used. Tor gets a new
	// consensus every hour or more.
	relayListLife = time.Hour
	// exitTries is how many exits a connection tries before it gives up.
	exitTries = 4
)

// countryUser starts the SOCKS name of connections that need a country, so
// they're known in Tor's events.
const countryUser = "onebrowser-exit-"

// circuitBuildTimeout is how long one circuit may take. Shorter in tests.
var circuitBuildTimeout = 20 * time.Second

// ErrNoExit means that Tor has no usable exit in the country.
var ErrNoExit = errors.New("Tor has no working exit in this country right now")

// describeWait is how long a country whose exits Tor doesn't have the
// descriptions of yet may take. Shorter in tests.
var describeWait = 20 * time.Second

var errNoSite = errors.New("Tor couldn't reach the site from this country")

var errTorControl = errors.New("Tor can't choose countries right now")

// torExits is the control connection for countries, one for the process as
// there's one Tor.
var torExits = &countryExits{}

// SetTorControl says where the running Tor takes commands: "127.0.0.1:port",
// or "unix:" and the path of its socket. cookieHex is the content of its
// cookie file, "" if it needs none. The apps that run Tor themselves (iPhone,
// iPad and Android) call it each time Tor has started; with StartTor the
// engine knows. An empty address means Tor is gone.
func SetTorControl(address, cookieHex string) { torExits.setControl(address, cookieHex) }

// TorExitCountriesJSON lists the countries that have Tor exits now and how
// many, most first: [{"code":"de","exits":600}]. Tor has to be connected. It
// can take a few seconds, so don't call it on the main thread.
func TorExitCountriesJSON() (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	s, err := torExits.toAsk(ctx)
	if err != nil {
		return "", err
	}
	exits, err := s.exits()
	if err != nil {
		return "", err
	}
	type country struct {
		Code  string `json:"code"`
		Exits int    `json:"exits"`
	}
	list := []country{}
	for code, relays := range exits.byCountry {
		n := 0
		for _, r := range slices.Concat(relays, exits.unsure[code]) {
			if torExits.judged(r.ip, code) != exitWrong {
				n++
			}
		}
		if n > 0 {
			list = append(list, country{code, n})
		}
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].Exits != list[j].Exits {
			return list[i].Exits > list[j].Exits
		}
		return list[i].Code < list[j].Code
	})
	b, _ := json.Marshal(list)
	return string(b), nil
}

// isCountryCode reports whether s is two letters.
func isCountryCode(s string) bool {
	return len(s) == 2 && strings.Trim(strings.ToLower(s), "abcdefghijklmnopqrstuvwxyz") == ""
}

// MARK: - The control connection

type countryExits struct {
	mu      sync.Mutex
	address string
	cookie  string
	session *exitSession
	used    time.Time // when a connection last asked for it

	checkMu sync.Mutex
	checks  map[string]exitCheck // by address and country
}

// exitCheck is what was found out about an exit.
type exitCheck struct {
	verdict verdict
	at      time.Time
}

// judged returns what is known about an exit, exitUnknown if it wasn't asked.
func (c *countryExits) judged(ip, country string) verdict {
	c.checkMu.Lock()
	defer c.checkMu.Unlock()
	if k := c.checks[ip+" "+country]; time.Since(k.at) < exitCheckLife {
		return k.verdict
	}
	return exitUnknown
}

// silent reports whether nobody answered about an exit just before.
func (c *countryExits) silent(ip, country string) bool {
	c.checkMu.Lock()
	defer c.checkMu.Unlock()
	k, ok := c.checks[ip+" "+country]
	return ok && k.verdict == exitUnknown && time.Since(k.at) < exitSilence
}

func (c *countryExits) judge(ip, country string, v verdict) {
	c.checkMu.Lock()
	defer c.checkMu.Unlock()
	if c.checks == nil {
		c.checks = map[string]exitCheck{}
	}
	c.checks[ip+" "+country] = exitCheck{v, time.Now()}
}

// releaseAfter is how long no connection needed a country. Shorter in tests.
var releaseAfter = circuitLife

func (c *countryExits) setControl(address, cookie string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.address, c.cookie = address, cookie
	if c.session != nil {
		c.session.ctrl.close()
		c.session = nil
	}
}

// get returns the open session, or opens one.
func (c *countryExits) get(ctx context.Context) (*exitSession, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.used = time.Now()
	if c.session != nil && !c.session.ended() {
		return c.session, nil
	}
	return c.start(ctx)
}

// start opens the session that places streams. It is called with c.mu held.
func (c *countryExits) start(ctx context.Context) (*exitSession, error) {
	s, err := c.open(ctx,
		"SETEVENTS CIRC STREAM SIGNAL CONF_CHANGED",
		// Last, so that no stream waits before the events come.
		"SETCONF __LeaveStreamsUnattached=1")
	c.session = s
	if err == nil {
		go func() {
			<-s.done
			c.restart(s)
		}()
	}
	return s, err
}

// restart opens a new session after s ended by itself. Tor still leaves all
// streams unattached then, so without this every other Tor tab would hang too.
func (c *countryExits) restart(s *exitSession) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.session != s {
		return // Tor is gone, no country is needed, or there is a new one
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	// If it can't be opened, Tor itself is in trouble, and get tries again.
	c.start(ctx)
}

// toAsk returns a session for questions only. Without an open one it makes one
// that leaves Tor as it is, and that ends with ctx.
func (c *countryExits) toAsk(ctx context.Context) (*exitSession, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.session != nil && !c.session.ended() {
		return c.session, nil
	}
	s, err := c.open(ctx)
	if err == nil {
		context.AfterFunc(ctx, s.ctrl.close)
	}
	return s, err
}

// open connects, signs in and sends cmds. It is called with c.mu held.
func (c *countryExits) open(ctx context.Context, cmds ...string) (*exitSession, error) {
	if c.address == "" {
		return nil, errTorControl
	}
	network, address := "tcp", c.address
	if path, ok := strings.CutPrefix(address, "unix:"); ok {
		network, address = "unix", path
	}
	d := net.Dialer{Timeout: 5 * time.Second}
	conn, err := d.DialContext(ctx, network, address)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", errTorControl, err)
	}
	s := &exitSession{
		done:     make(chan struct{}),
		waiting:  map[string]*placement{},
		streams:  map[string]*placement{},
		circuits: map[string]*exitCircuit{},
		current:  map[string]*exitCircuit{},
		building: map[string]*sync.Mutex{},
		left:     map[string]string{},
	}
	s.ctrl = newTorControl(conn, nil, s.event, func() { close(s.done) })
	for _, cmd := range append([]string{strings.TrimSpace("AUTHENTICATE " + c.cookie)}, cmds...) {
		if _, err := s.ctrl.command(cmd); err != nil {
			s.ctrl.close()
			return nil, fmt.Errorf("%w: %v", errTorControl, err)
		}
	}
	return s, nil
}

// release gives streams back to Tor when no country is needed any more: the
// config has none, and no tab used one of its own for a while.
func (c *countryExits) release() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if s := c.session; s != nil && time.Since(c.used) > releaseAfter {
		c.session = nil
		s.ctrl.command("RESETCONF __LeaveStreamsUnattached")
		s.ctrl.close()
	}
}

// exitSession is one control connection and what is known through it.
type exitSession struct {
	ctrl *torControl
	done chan struct{} // closed when the connection ends

	mu       sync.Mutex
	waiting  map[string]*placement   // by the local address of the connection to Tor's SOCKS port
	streams  map[string]*placement   // by Tor's stream id
	circuits map[string]*exitCircuit // made here, by Tor's circuit id
	current  map[string]*exitCircuit // the one new connections join, by profile
	building map[string]*sync.Mutex  // one circuit at a time for a profile
	left     map[string]string       // the exit a profile had when a new address was asked for

	listMu sync.Mutex
	list   *exitList
}

func (s *exitSession) ended() bool {
	select {
	case <-s.done:
		return true
	default:
		return false
	}
}

// placement is a connection to Tor's SOCKS port that needs a circuit.
type placement struct {
	stream string
	events chan streamEvent
}

type streamEvent struct{ stream, status, circuit, remote string }

// exitCircuit is a circuit made for one profile.
type exitCircuit struct {
	id, country string
	exit        string
	built       chan struct{} // closed when it's built or has failed
	ok, closed  bool
	reason      string    // why it failed
	since       time.Time // when the first connection joined
	worked      bool      // a site was reached through it
	failures    int       // sites it couldn't reach since then
}

// event takes one line from Tor. It runs on the reading goroutine, so it must
// not send commands itself.
func (s *exitSession) event(line string) {
	f := strings.Fields(line)
	if len(f) == 0 {
		return
	}
	setting, _, _ := strings.Cut(f[0], "=")
	switch {
	case line == "SIGNAL NEWNYM", setting == "UseBridges", setting == "Bridge", setting == "DisableNetwork":
		// New addresses were asked for, or there's another way into Tor.
		s.mu.Lock()
		defer s.mu.Unlock()
		for key, c := range s.current {
			if line == "SIGNAL NEWNYM" {
				s.left[key] = c.exit
			}
			go s.retire(key, c)
		}
	case len(f) >= 3 && f[0] == "CIRC":
		s.mu.Lock()
		defer s.mu.Unlock()
		c := s.circuits[f[1]]
		if c == nil {
			return
		}
		switch f[2] {
		case "BUILT":
			if !c.ok && !c.closed {
				c.ok = true
				close(c.built)
			}
		case "FAILED", "CLOSED":
			if !c.ok && !c.closed {
				_, c.reason, _ = strings.Cut(line, " REASON=")
				close(c.built)
			}
			c.closed = true
			delete(s.circuits, c.id)
			for key, now := range s.current {
				if now == c {
					delete(s.current, key)
				}
			}
		}
	case len(f) >= 5 && f[0] == "STREAM":
		id, status := f[1], f[2]
		s.mu.Lock()
		p := s.streams[id]
		if p == nil && (status == "NEW" || status == "NEWRESOLVE") {
			for _, field := range f[5:] {
				if source, ok := strings.CutPrefix(field, "SOURCE_ADDR="); ok {
					if p = s.waiting[source]; p != nil {
						delete(s.waiting, source)
						s.streams[id] = p
					}
				}
			}
		}
		if status == "CLOSED" || status == "FAILED" {
			delete(s.streams, id)
		}
		s.mu.Unlock()
		if p != nil {
			remote := ""
			for _, field := range f[5:] {
				if v, ok := strings.CutPrefix(field, "REMOTE_REASON="); ok {
					remote = v
				}
			}
			select {
			case p.events <- streamEvent{id, status, f[3], remote}:
			default: // nobody listens once the connection is open
			}
			return
		}
		if status == "CONTROLLER_WAIT" && !strings.Contains(line, ` SOCKS_USERNAME="`+countryUser) {
			// Not one of ours: Tor chooses. Only once Tor says that it
			// waits: it places its own streams (fetching its lists) itself,
			// and this would take those off their circuits again. A stream
			// that needs a country but that nobody waits for any more
			// mustn't go out through another one either.
			go s.ctrl.command("ATTACHSTREAM " + id + " 0")
		}
	}
}

// MARK: - Connections

// countryOutbound opens connections that leave Tor in one country.
type countryOutbound struct {
	exits   *countryExits
	socks   string       // Tor's SOCKS address
	key     string       // the profile: its connections share a circuit
	country string       // lower case
	only    *exitCircuit // for questions about this circuit's exit
}

// Close leaves the circuit, so a new config doesn't change the address.
func (o *countryOutbound) Close() error { return nil }

func (o *countryOutbound) Dial(ctx context.Context, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	s, err := o.exits.get(ctx)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)

	p := &placement{events: make(chan streamEvent, 16)}
	var local string
	socks := &socksOutbound{
		server: o.socks, username: countryUser + o.key, password: "x",
		via: func(ctx context.Context, a string) (net.Conn, error) {
			var d net.Dialer
			conn, err := d.DialContext(ctx, "tcp", a)
			if err == nil {
				// Before Tor hears where to, so its event finds this.
				local = conn.LocalAddr().String()
				s.mu.Lock()
				s.waiting[local] = p
				s.mu.Unlock()
			}
			return conn, err
		},
	}
	placed := make(chan error, 1)
	go func() {
		err := o.place(ctx, s, p, host, port)
		if err != nil {
			cancel(err)
		}
		placed <- err
	}()
	conn, err := socks.Dial(ctx, addr)
	if err != nil {
		cancel(err) // place may still be waiting
	}
	placeErr := <-placed
	s.mu.Lock()
	delete(s.waiting, local)
	if p.stream != "" {
		delete(s.streams, p.stream)
	}
	s.mu.Unlock()
	switch {
	case err != nil && placeErr != nil && !errors.Is(placeErr, err):
		if cause := context.Cause(ctx); cause != nil {
			return nil, cause
		}
		return nil, placeErr
	case err != nil:
		return nil, err
	case placeErr != nil:
		// Tor connected it, but not in a way known to be right.
		conn.Close()
		return nil, placeErr
	}
	return conn, nil
}

// place puts a connection on a circuit that ends in the country, and returns
// nil once Tor has connected it over that circuit.
func (o *countryOutbound) place(ctx context.Context, s *exitSession, p *placement, host, port string) error {
	// An onion site is inside Tor: there's no exit, and Tor makes the way there.
	onion := strings.HasSuffix(canonicalName(host), ".onion.")
	tried := map[string]bool{} // exits that wouldn't connect
	var circuit *exitCircuit
	none := ErrNoExit // the error when all exits were tried
	for {
		var e streamEvent
		select {
		case e = <-p.events:
		case <-ctx.Done():
			return context.Cause(ctx)
		case <-s.done:
			return errTorControl
		}
		switch e.status {
		case "NEW", "DETACHED":
			p.stream = e.stream
			if onion {
				if _, err := s.ctrl.command("ATTACHSTREAM " + e.stream + " 0"); err != nil {
					return err
				}
				continue
			}
			if o.only != nil {
				if circuit != nil {
					return errNoSite
				}
				circuit = o.only
				if _, err := s.ctrl.command("ATTACHSTREAM " + e.stream + " " + circuit.id); err != nil {
					return errCheckEnded
				}
				continue
			}
			if circuit != nil {
				if s.siteFailed(circuit, e.remote) {
					return errNoSite
				}
				if e.remote != "" {
					// The last answer came from an exit in the country.
					none = errNoSite
				}
				tried[circuit.exit] = true
				s.retire(o.key, circuit)
			}
			for attached := false; !attached; {
				if len(tried) >= exitTries {
					return none
				}
				var err error
				if circuit, err = s.circuit(ctx, o, port, tried); err != nil {
					if errors.Is(err, ErrNoExit) && none != ErrNoExit {
						return none
					}
					return err
				}
				if _, err := s.ctrl.command("ATTACHSTREAM " + e.stream + " " + circuit.id); err != nil {
					if s.ended() {
						return errTorControl
					}
					// The circuit may have closed just now.
					tried[circuit.exit] = true
					s.retire(o.key, circuit)
					continue
				}
				attached = true
			}
		case "SUCCEEDED":
			if onion {
				return nil
			}
			if circuit != nil && e.circuit == circuit.id {
				s.mu.Lock()
				circuit.worked, circuit.failures = true, 0
				s.mu.Unlock()
				return nil
			}
			return errors.New("Tor used another country, so the connection was closed")
		case "FAILED", "CLOSED":
			return errNoSite
		}
	}
}

// siteFailed reports whether a connection failed because of the site, so the
// circuit stays: one dead site mustn't give the whole group a new address. An
// exit that never reached a site, or fails at several in a row, is given up.
func (s *exitSession) siteFailed(c *exitCircuit, remote string) bool {
	switch remote {
	case "RESOLVEFAILED", "TIMEOUT", "NOROUTE", "CONNECTREFUSED", "CONNRESET", "MISC":
	default:
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	c.failures++
	return c.worked && c.failures < 5
}

// MARK: - Circuits

// circuit returns the profile's circuit, or makes one.
func (s *exitSession) circuit(ctx context.Context, o *countryOutbound, port string, avoid map[string]bool) (*exitCircuit, error) {
	key, country := o.key, o.country
	s.mu.Lock()
	one := s.building[key]
	if one == nil {
		one = &sync.Mutex{}
		s.building[key] = one
	}
	s.mu.Unlock()
	// A page opens many connections at once: the first makes the circuit.
	one.Lock()
	defer one.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, context.Cause(ctx)
	}

	s.mu.Lock()
	c := s.current[key]
	fresh := c == nil
	usable := c != nil && c.ok && !c.closed && c.country == country && !avoid[c.exit] && time.Since(c.since) < circuitLife
	s.mu.Unlock()
	if fresh {
		if err := s.connected(ctx); err != nil {
			return nil, err
		}
	}
	list, err := s.exits()
	if err != nil {
		return nil, err
	}
	if usable {
		// Without a description now, the exit is still the one it was.
		if d := s.descriptor(c.exit); !d.known || policyAllows(d.policy, port) {
			return c, nil
		}
	}
	s.retire(key, nil)

	why := ErrNoExit
	failed := map[string]bool{}
	for fp := range avoid {
		failed[fp] = true
	}
	// A new address is another one, if the country has another exit.
	s.mu.Lock()
	left := list.all[s.left[key]]
	s.mu.Unlock()
	// Exits that sites see in another country are left out, and doubtful ones
	// come last.
	var from, last []*torRelay
	for _, r := range slices.Concat(list.byCountry[country], list.unsure[country]) {
		switch v := o.exits.judged(r.ip, country); {
		case v == exitWrong:
		case v == exitUnsure, v == exitUnknown && slices.Contains(list.unsure[country], r), left != nil && r.ip == left.ip:
			last = append(last, r)
		default:
			from = append(from, r)
		}
	}
	use := func(c *exitCircuit) (*exitCircuit, error) {
		s.mu.Lock()
		s.current[key] = c
		s.mu.Unlock()
		return c, nil
	}
	drop := func(c *exitCircuit) {
		if c != nil {
			go s.ctrl.command("CLOSECIRCUIT " + c.id)
		}
	}
	var doubtful *exitCircuit // the first one that would do
	checked, broken := 0, 0
	for broken < exitTries && checked < exitChecks {
		exit, lacking := s.pickExit(from, port, failed)
		if exit == nil && lacking && doubtful == nil {
			// Tor fetches the descriptions after the list, so just after it
			// has connected a country with few exits may have none yet.
			again, err := s.awaitDescription(ctx, list, country)
			if err != nil {
				return nil, err
			}
			if again {
				continue
			}
		}
		if exit == nil {
			if exit, lacking = s.pickExit(last, port, failed); exit == nil && lacking && doubtful == nil {
				again, err := s.awaitDescription(ctx, list, country)
				if err != nil {
					return nil, err
				}
				if again {
					continue
				}
			}
		}
		if exit == nil {
			break
		}
		// Nothing new to find out about this one, and it's no better.
		if doubtful != nil && o.exits.judged(exit.ip, country) == exitUnsure {
			failed[exit.fp] = true
			continue
		}
		c, err := s.build(ctx, list, exit, country)
		if err != nil {
			if ctx.Err() != nil {
				drop(doubtful)
				return nil, context.Cause(ctx)
			}
			if s.ended() {
				return nil, errTorControl
			}
			if errors.Is(err, errNoEntry) {
				if doubtful != nil {
					break
				}
				return nil, err
			}
			why = fmt.Errorf("%w (%v)", ErrNoExit, err)
			broken++
			failed[exit.fp] = true
			continue
		}
		failed[exit.fp] = true
		v := o.exits.judged(exit.ip, country)
		if v == exitUnknown {
			checked++
			v = s.check(ctx, o, c, exit)
			if ctx.Err() != nil {
				drop(c)
				drop(doubtful)
				return nil, context.Cause(ctx)
			}
		}
		switch {
		case v == exitWrong:
			why = ErrNoExit
			drop(c)
		case v == exitUnsure && doubtful == nil:
			doubtful = c
		case v == exitUnsure:
			drop(c)
		default:
			drop(doubtful)
			return use(c)
		}
	}
	if doubtful != nil {
		s.mu.Lock()
		open := !doubtful.closed
		s.mu.Unlock()
		if open {
			return use(doubtful)
		}
	}
	return nil, why
}

// check asks which country sites see behind a circuit, and remembers it. If
// nobody answers, the exit counts as what the app's own list says.
func (s *exitSession) check(ctx context.Context, o *countryOutbound, c *exitCircuit, exit *torRelay) verdict {
	listed := exitDoubts[exit.ip+" "+o.country]
	v := exitUnknown
	if !o.exits.silent(exit.ip, o.country) {
		about := *o
		about.only = c
		v = judgeExit(o.country, askExit(ctx, about.Dial), listed)
		if ctx.Err() == nil {
			o.exits.judge(exit.ip, o.country, v)
		}
	}
	if v == exitUnknown && listed != "" {
		return exitUnsure
	}
	return v
}

// awaitDescription waits a moment for Tor to fetch the description of an exit
// in the country, and reports whether to look again. The wait is counted for
// all connections together, so they don't wait one after the other.
func (s *exitSession) awaitDescription(ctx context.Context, list *exitList, country string) (bool, error) {
	s.mu.Lock()
	since, ok := list.lacking[country]
	if !ok {
		since = time.Now()
		list.lacking[country] = since
	}
	s.mu.Unlock()
	if time.Since(since) > describeWait {
		return false, nil
	}
	select {
	case <-time.After(500 * time.Millisecond):
		return true, nil
	case <-ctx.Done():
		return false, context.Cause(ctx)
	case <-s.done:
		return false, errTorControl
	}
}

// connected waits until Tor has connected, as Tor itself does with a page
// opened too early.
func (s *exitSession) connected(ctx context.Context) error {
	for {
		lines, err := s.ctrl.command("GETINFO status/circuit-established")
		if err != nil {
			return err
		}
		if strings.HasSuffix(lines[0], "=1") {
			return nil
		}
		select {
		case <-time.After(500 * time.Millisecond):
		case <-ctx.Done():
			return context.Cause(ctx)
		case <-s.done:
			return errTorControl
		}
	}
}

// retire takes a profile's circuit out of use, any circuit or only this one.
// Connections on it go on; Tor closes it after them.
func (s *exitSession) retire(key string, only *exitCircuit) {
	s.mu.Lock()
	c := s.current[key]
	if c == nil || only != nil && c != only {
		s.mu.Unlock()
		return
	}
	delete(s.current, key)
	s.mu.Unlock()
	go s.ctrl.command("CLOSECIRCUIT " + c.id + " IfUnused")
}

// build makes a circuit to exit and waits until it's ready.
func (s *exitSession) build(ctx context.Context, list *exitList, exit *torRelay, country string) (*exitCircuit, error) {
	entry, err := s.entry(ctx, list, exit)
	if err != nil {
		return nil, err
	}
	c := &exitCircuit{country: country, exit: exit.fp, built: make(chan struct{}), since: time.Now()}
	// Purpose "controller" keeps Tor from putting other profiles' streams on it.
	if err := s.extend(c, "$"+entry[0]+",$"+entry[1]+",$"+exit.fp+" purpose=controller"); err != nil {
		return nil, err
	}
	return c, s.await(ctx, c)
}

// extend starts a new circuit and notes its id before its events are read.
func (s *exitSession) extend(c *exitCircuit, rest string) error {
	_, err := s.ctrl.commandThen(strings.TrimSpace("EXTENDCIRCUIT 0 "+rest), func(last string) {
		if id, ok := strings.CutPrefix(last, "EXTENDED "); ok {
			s.mu.Lock()
			c.id = strings.TrimSpace(id)
			s.circuits[c.id] = c
			s.mu.Unlock()
		}
	})
	if err == nil && c.id == "" {
		err = errTorControl
	}
	return err
}

func (s *exitSession) await(ctx context.Context, c *exitCircuit) error {
	timeout := time.NewTimer(circuitBuildTimeout)
	defer timeout.Stop()
	var err error
	select {
	case <-c.built:
		s.mu.Lock()
		ok := c.ok && !c.closed
		s.mu.Unlock()
		if ok {
			return nil
		}
		return fmt.Errorf("Tor couldn't build the circuit: %s", c.reason)
	case <-timeout.C:
		err = errors.New("Tor took too long to build the circuit")
	case <-ctx.Done():
		err = context.Cause(ctx)
	case <-s.done:
		return errTorControl
	}
	go s.ctrl.command("CLOSECIRCUIT " + c.id)
	return err
}

var errNoEntry = errors.New("Tor has no circuit to start from yet")

// entry returns the first two relays for a circuit to exit, from a circuit
// that Tor built by its own rules.
func (s *exitSession) entry(ctx context.Context, list *exitList, exit *torRelay) ([]string, error) {
	built := 0
	for try := 0; ; try++ {
		lines, err := s.ctrl.command("GETINFO circuit-status")
		if err != nil {
			return nil, err
		}
		var fresh, used [][]string
		taken := map[string]bool{} // second relays of circuits made here
		var paths [][]string
		for _, l := range lines {
			for _, l := range strings.Split(l, "\n") {
				id, path, ok := parseCircuit(l)
				if !ok {
					continue
				}
				s.mu.Lock()
				ours := s.circuits[id]
				s.mu.Unlock()
				if ours != nil && ours.country != "" {
					taken[path[1]] = true
				} else {
					paths = append(paths, path[:2])
				}
			}
		}
		for _, p := range paths {
			if s.conflict(list, exit, p) {
				continue
			}
			if taken[p[1]] {
				used = append(used, p)
			} else {
				fresh = append(fresh, p)
			}
		}
		// Another second relay than the other profiles have, if there is one.
		if len(fresh) == 0 && try >= 1 {
			fresh = used
		}
		if len(fresh) > 0 {
			return fresh[rand.IntN(len(fresh))], nil
		}
		if built >= 8 || try >= 10 {
			return nil, fmt.Errorf("%w (%d circuits, none fits; built %d in %d tries)", errNoEntry, len(paths), built, try)
		}
		c := &exitCircuit{built: make(chan struct{})}
		if err := s.extend(c, ""); err != nil {
			return nil, fmt.Errorf("%w: %v", errNoEntry, err)
		}
		if err := s.await(ctx, c); err == nil {
			if built++; built < 3 {
				continue
			}
		}
		// Several can fail, or not fit, when a relay goes or the network
		// changes, so give it a little longer each time.
		select {
		case <-time.After(time.Duration(try) * 200 * time.Millisecond):
		case <-ctx.Done():
			return nil, context.Cause(ctx)
		case <-s.done:
			return nil, errTorControl
		}
	}
}

// parseCircuit reads a line of GETINFO circuit-status, for built circuits of
// three relays or more that Tor made for ordinary connections:
// 7 BUILT $FP~name,$FP~name,$FP~name BUILD_FLAGS=... PURPOSE=GENERAL ...
func parseCircuit(line string) (id string, path []string, ok bool) {
	f := strings.Fields(strings.TrimPrefix(line, "circuit-status="))
	if len(f) < 4 || f[1] != "BUILT" {
		return "", nil, false
	}
	general := false
	for _, field := range f[3:] {
		switch field {
		case "PURPOSE=GENERAL", "PURPOSE=CONFLUX_LINKED", "PURPOSE=CONFLUX_UNLINKED":
			general = true
		}
	}
	for _, hop := range strings.Split(f[2], ",") {
		fp := strings.TrimPrefix(hop, "$")
		if i := strings.IndexAny(fp, "~="); i >= 0 {
			fp = fp[:i]
		}
		if len(fp) != 40 {
			return "", nil, false
		}
		path = append(path, fp)
	}
	return f[0], path, general && len(path) >= 3
}

// conflict reports whether exit may not follow these relays: it's one of
// them, or near one in the network, or run by the same people.
func (s *exitSession) conflict(list *exitList, exit *torRelay, path []string) bool {
	own := s.descriptor(exit.fp)
	for _, fp := range path {
		if fp == exit.fp {
			return true
		}
		// A bridge isn't in the list.
		if other := list.all[fp]; other != nil && sameSubnet(other.ip, exit.ip) {
			return true
		}
		if own.family[fp] {
			return true
		}
		for member := range s.descriptor(fp).family {
			if member == exit.fp || strings.Contains(member, ":") && own.family[member] {
				return true
			}
		}
	}
	return false
}

// sameSubnet is Tor's EnforceDistinctSubnets, a /16.
func sameSubnet(a, b string) bool {
	x, y := net.ParseIP(a).To4(), net.ParseIP(b).To4()
	return x != nil && y != nil && !x.IsLoopback() && x[0] == y[0] && x[1] == y[1]
}

// MARK: - Relays

type torRelay struct {
	fp, ip    string
	bandwidth int
}

type exitList struct {
	made      time.Time
	all       map[string]*torRelay
	byCountry map[string][]*torRelay
	unsure    map[string][]*torRelay // perhaps in the country, for when those fail
	lacking   map[string]time.Time   // since when a country waits for descriptions
}

// exits returns the exits by country.
func (s *exitSession) exits() (*exitList, error) {
	s.listMu.Lock()
	defer s.listMu.Unlock()
	if s.list != nil && time.Since(s.list.made) < relayListLife {
		return s.list, nil
	}
	lines, err := s.ctrl.command("GETINFO ns/all")
	if err != nil {
		return nil, err
	}
	all, exits := parseRelays(strings.Join(lines, "\n"))
	if len(exits) == 0 {
		return nil, errors.New("Tor doesn't have its list of relays yet")
	}
	list := &exitList{made: time.Now(), all: all, byCountry: map[string][]*torRelay{}, unsure: map[string][]*torRelay{}, lacking: map[string]time.Time{}}
	const batch = 300
	for start := 0; start < len(exits); start += batch {
		part := exits[start:min(start+batch, len(exits))]
		cmd := "GETINFO"
		byIP := map[string][]*torRelay{}
		for _, r := range part {
			if byIP[r.ip] == nil {
				cmd += " ip-to-country/" + r.ip
			}
			byIP[r.ip] = append(byIP[r.ip], r)
		}
		lines, err := s.ctrl.command(cmd)
		if err != nil {
			return nil, fmt.Errorf("Tor can't tell countries: %w", err)
		}
		for _, l := range lines {
			ip, code, ok := strings.Cut(strings.TrimPrefix(l, "ip-to-country/"), "=")
			if ok && isCountryCode(code) { // "??" is unknown
				code = strings.ToLower(code)
				switch exitDoubts[ip+" "+code] {
				case "":
					list.byCountry[code] = append(list.byCountry[code], byIP[ip]...)
				case "unsure":
					list.unsure[code] = append(list.unsure[code], byIP[ip]...)
				}
			}
		}
	}
	for code, relays := range list.unsure {
		if len(list.byCountry[code]) == 0 {
			list.byCountry[code] = relays
			delete(list.unsure, code)
		}
	}
	s.list = list
	return list, nil
}

// parseRelays reads GETINFO ns/all: all running relays, and those that are exits.
func parseRelays(text string) (map[string]*torRelay, []*torRelay) {
	all := map[string]*torRelay{}
	var exits []*torRelay
	var r *torRelay
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimPrefix(line, "ns/all=")
		f := strings.Fields(line)
		if len(f) < 2 {
			continue
		}
		switch f[0] {
		case "r":
			// r name identity digest date time ip orport dirport
			r = nil
			if len(f) < 9 {
				continue
			}
			id, err := base64.RawStdEncoding.DecodeString(f[2])
			if err != nil || len(id) != 20 || net.ParseIP(f[6]) == nil {
				continue
			}
			r = &torRelay{fp: strings.ToUpper(hex.EncodeToString(id)), ip: f[6]}
		case "s":
			if r == nil {
				continue
			}
			flags := map[string]bool{}
			for _, flag := range f[1:] {
				flags[flag] = true
			}
			if !flags["Running"] || !flags["Valid"] {
				r = nil
				continue
			}
			all[r.fp] = r
			if flags["Exit"] && flags["Fast"] && !flags["BadExit"] {
				exits = append(exits, r)
			}
		case "w":
			if r != nil {
				if v, ok := strings.CutPrefix(f[1], "Bandwidth="); ok {
					r.bandwidth, _ = strconv.Atoi(v)
				}
			}
		}
	}
	return all, exits
}

// pickExit picks an exit that lets port through, faster ones more often. Without
// one it says whether Tor still lacks the description of any of them.
func (s *exitSession) pickExit(from []*torRelay, port string, avoid map[string]bool) (exit *torRelay, lacking bool) {
	var left []*torRelay
	total := 0
	for _, r := range from {
		if !avoid[r.fp] {
			left = append(left, r)
			total += r.bandwidth + 1
		}
	}
	for len(left) > 0 {
		n := rand.IntN(total)
		i := 0
		for ; n >= left[i].bandwidth+1; i++ {
			n -= left[i].bandwidth + 1
		}
		d := s.descriptor(left[i].fp)
		if d.known && policyAllows(d.policy, port) {
			return left[i], false
		}
		lacking = lacking || !d.known
		total -= left[i].bandwidth + 1
		left = append(left[:i], left[i+1:]...)
	}
	return nil, lacking
}

// descriptor is what the engine needs from a relay's microdescriptor.
type descriptor struct {
	known  bool            // Tor has it
	family map[string]bool // fingerprints, and family ids such as "ed25519:..."
	policy string          // e.g. "accept 80,443"
}

func (s *exitSession) descriptor(fp string) descriptor {
	d := descriptor{family: map[string]bool{}}
	lines, err := s.ctrl.command("GETINFO md/id/" + fp)
	if err != nil {
		return d // a bridge has none
	}
	d.known = true
	for _, line := range strings.Split(strings.Join(lines, "\n"), "\n") {
		key, value, _ := strings.Cut(line, " ")
		switch key {
		case "family":
			for _, m := range strings.Fields(value) {
				m = strings.TrimPrefix(m, "$")
				if len(m) >= 40 {
					d.family[strings.ToUpper(m[:40])] = true
				}
			}
		case "family-ids":
			for _, m := range strings.Fields(value) {
				d.family[m] = true
			}
		case "p":
			d.policy = value
		}
	}
	return d
}

// policyAllows reads a port summary such as "accept 80,443,6660-6669". An
// empty one lets nothing through.
func policyAllows(policy, port string) bool {
	n, err := strconv.Atoi(port)
	verb, ports, ok := strings.Cut(policy, " ")
	if err != nil || !ok {
		return false
	}
	listed := false
	for _, r := range strings.Split(ports, ",") {
		from, to, isRange := strings.Cut(r, "-")
		if !isRange {
			to = from
		}
		a, err1 := strconv.Atoi(from)
		b, err2 := strconv.Atoi(to)
		if err1 == nil && err2 == nil && a <= n && n <= b {
			listed = true
		}
	}
	return listed == (verb == "accept")
}
