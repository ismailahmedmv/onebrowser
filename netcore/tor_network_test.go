package onecore

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// A small Tor network on this computer, made of real tor programs, to test
// countries end to end. Each relay has an address of its own in 127.0.0.0/8
// and a country file made for the test puts those in countries. An exit
// connects from its own address, so the test site sees which one was used.
// Runs where tor and tor-gencert are installed (apt install tor).

type labRelay struct{ name, ip, country string }

var labExits = []labRelay{
	{"de1", "127.10.1.1", "DE"}, {"de2", "127.10.2.1", "DE"},
	{"nl1", "127.11.1.1", "NL"}, {"nl2", "127.11.2.1", "NL"},
	{"se1", "127.12.1.1", "SE"},
}

func freeTorPort(t *testing.T, ip string) int {
	l, err := net.Listen("tcp", ip+":0")
	if err != nil {
		t.Skipf("this computer has no address %s: %v", ip, err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

type torLab struct {
	t       *testing.T
	dir     string
	geoip   string
	common  string
	relays  map[string]*exec.Cmd
	torPath string
}

func startTorLab(t *testing.T) *torLab {
	torPath, err := exec.LookPath("tor")
	gencert, err2 := exec.LookPath("tor-gencert")
	if err != nil || err2 != nil {
		if os.Getenv("ONECORE_NEED_TOR") != "" {
			t.Fatal("tor and tor-gencert aren't installed")
		}
		t.Skip("tor isn't installed")
	}
	lab := &torLab{t: t, dir: t.TempDir(), torPath: torPath, relays: map[string]*exec.Cmd{}}
	t.Cleanup(func() {
		for _, c := range lab.relays {
			c.Process.Kill()
			c.Wait()
		}
	})
	lab.geoip = filepath.Join(lab.dir, "geo")
	os.Mkdir(lab.geoip, 0o700)
	var geo strings.Builder
	for _, r := range labExits {
		a := netip.MustParseAddr(r.ip).As4()
		n := uint32(a[0])<<24 | uint32(a[1])<<16 | uint32(a[2])<<8
		fmt.Fprintf(&geo, "%d,%d,%s\n", n, n+255, r.country)
	}
	os.WriteFile(filepath.Join(lab.geoip, "geoip"), []byte(geo.String()), 0o600)
	os.WriteFile(filepath.Join(lab.geoip, "geoip6"), nil, 0o600)

	// Three authorities, which also are the guards and middle relays.
	type authority struct {
		dir, ip string
		or, web int
	}
	var auths []authority
	var servers string
	for i := range 3 {
		a := authority{filepath.Join(lab.dir, fmt.Sprint("auth", i)), fmt.Sprintf("127.%d.1.1", 20+i), 0, 0}
		a.or, a.web = freeTorPort(t, a.ip), freeTorPort(t, a.ip)
		keys := filepath.Join(a.dir, "keys")
		os.MkdirAll(keys, 0o700)
		os.Chmod(a.dir, 0o700)
		cmd := exec.Command(gencert, "--create-identity-key", "--passphrase-fd", "0", "-m", "12",
			"-a", fmt.Sprintf("%s:%d", a.ip, a.web),
			"-i", keys+"/authority_identity_key", "-s", keys+"/authority_signing_key", "-c", keys+"/authority_certificate")
		cmd.Stdin = strings.NewReader("test\n")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("tor-gencert: %v\n%s", err, out)
		}
		cert, _ := os.ReadFile(keys + "/authority_certificate")
		_, rest, _ := strings.Cut(string(cert), "\nfingerprint ")
		v3, _, _ := strings.Cut(rest, "\n")
		out, err := exec.Command(torPath, "--ignore-missing-torrc", "-f", "/nonexistent", "--quiet", "--DataDirectory", a.dir, "--ORPort", fmt.Sprint(a.or),
			"--Nickname", fmt.Sprint("auth", i), "--DirAuthority", "x orport=1 v3ident="+strings.Repeat("A", 40)+" 127.0.0.1:1 "+strings.Repeat("B", 40),
			"--Address", a.ip, "--list-fingerprint").CombinedOutput()
		f := strings.Fields(string(out))
		if err != nil || len(f) < 11 {
			t.Fatalf("tor --list-fingerprint: %v\n%s", err, out)
		}
		fp := strings.Join(f[len(f)-10:], "")
		servers += fmt.Sprintf("DirAuthority auth%d orport=%d no-v2 v3ident=%s %s:%d %s\n", i, a.or, strings.TrimSpace(v3), a.ip, a.web, fp)
		auths = append(auths, a)
	}
	lab.common = "TestingTorNetwork 1\nAssumeReachable 1\nAvoidDiskWrites 1\nShutdownWaitLength 0\n" +
		"V3AuthVotingInterval 10 seconds\nPathsNeededToBuildCircuits 0.25\nLog notice stdout\n" + servers
	for i, a := range auths {
		lab.start(fmt.Sprint("auth", i), a.dir, fmt.Sprintf(
			"Address %s\nOutboundBindAddress %s\nORPort %s:%d\nDirPort %s:%d\nSocksPort 0\nNickname auth%d\nContactInfo test\nExitRelay 0\n"+
				"AuthoritativeDirectory 1\nV3AuthoritativeDirectory 1\nTestingV3AuthInitialVotingInterval 5 seconds\n"+
				"TestingV3AuthInitialVoteDelay 2 seconds\nTestingV3AuthInitialDistDelay 2 seconds\nV3AuthVoteDelay 2 seconds\nV3AuthDistDelay 2 seconds\n"+
				"TestingDirAuthVoteGuard *\nTestingMinExitFlagThreshold 0\nAuthDirMaxServersPerAddr 0\n",
			a.ip, a.ip, a.ip, a.or, a.ip, a.web, i))
	}
	for i := range 2 {
		lab.relay(labRelay{fmt.Sprint("mid", i), fmt.Sprintf("127.%d.1.1", 30+i), ""})
	}
	for _, r := range labExits {
		lab.relay(r)
	}
	return lab
}

func (lab *torLab) relay(r labRelay) {
	policy := "ExitRelay 0\n"
	if r.country != "" {
		// An exit refuses circuits from relays it hasn't heard of yet,
		// which a network this young is full of.
		policy = "RefuseUnknownExits 0\nExitRelay 1\nExitPolicyRejectPrivate 0\nExitPolicy accept *:*\n"
	}
	lab.start(r.name, filepath.Join(lab.dir, r.name), fmt.Sprintf(
		"Address %s\nOutboundBindAddress %s\nORPort %s:%d\nSocksPort 0\nNickname %s\nContactInfo test\n%s",
		r.ip, r.ip, r.ip, freeTorPort(lab.t, r.ip), r.name, policy))
}

func (lab *torLab) start(name, dir, text string) {
	os.MkdirAll(dir, 0o700)
	torrc := filepath.Join(dir, "torrc")
	os.WriteFile(torrc, []byte(lab.common+"DataDirectory "+dir+"\n"+text), 0o600)
	log, _ := os.Create(filepath.Join(dir, "log"))
	// Ends with the test, also when that is killed.
	cmd := exec.Command(lab.torPath, "-f", torrc, "--defaults-torrc", os.DevNull, "--__OwningControllerProcess", fmt.Sprint(os.Getpid()))
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Start(); err != nil {
		lab.t.Fatal(err)
	}
	lab.relays[name] = cmd
}

func (lab *torLab) stop(name string) {
	lab.relays[name].Process.Kill()
	lab.relays[name].Wait()
	delete(lab.relays, name)
}

// options are the lab's settings as the engine gives options to Tor.
func (lab *torLab) options() string {
	var out []string
	for _, l := range strings.Split(lab.common, "\n") {
		if !strings.HasPrefix(l, "Log ") && !strings.HasPrefix(l, "AvoidDiskWrites") && !strings.HasPrefix(l, "V3Auth") {
			out = append(out, l)
		}
	}
	return strings.Join(out, "\n")
}

func TestTorCountries(t *testing.T) {
	lab := startTorLab(t)

	// A site that answers with the address it was reached from. Not on
	// 127.0.0.1: tor doesn't use OutboundBindAddress towards that.
	site, err := net.Listen("tcp", ownAddress(t)+":0")
	if err != nil {
		t.Fatal(err)
	}
	defer site.Close()
	go func() {
		for {
			c, err := site.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				b := make([]byte, 1)
				for {
					if _, err := c.Read(b); err != nil {
						return
					}
					host, _, _ := net.SplitHostPort(c.RemoteAddr().String())
					fmt.Fprintf(c, "%-15s", host)
				}
			}()
		}
	}()

	// A client that starts before the network knows all exits can take minutes
	// to hear of the rest.
	waitForTor(t, 150*time.Second, "the authorities to list all exits", func() bool {
		for i := range 3 {
			b, _ := os.ReadFile(filepath.Join(lab.dir, fmt.Sprint("auth", i), "cached-microdesc-consensus"))
			if strings.Count(string(b), "\ns Exit ") != len(labExits) {
				return false
			}
		}
		return true
	})
	if err := StartTor(lab.torPath, filepath.Join(lab.dir, "client"), lab.geoip, lab.options()); err != nil {
		t.Fatal(err)
	}
	defer StopTor()
	countries := map[string]string{} // by address
	for _, r := range labExits {
		countries[r.ip] = strings.ToLower(r.country)
	}
	waitForTor(t, 90*time.Second, "Tor to connect", func() bool { return strings.Contains(TorStatusJSON(), `"progress":100`) })
	waitForTor(t, 150*time.Second, "all exits to be listed", func() bool {
		if s, err := torExits.get(context.Background()); err == nil {
			s.listMu.Lock()
			s.list = nil
			s.listMu.Unlock()
		}
		got, _ := TorExitCountriesJSON()
		return got == `[{"code":"de","exits":2},{"code":"nl","exits":2},{"code":"se","exits":1}]`
	})

	// Two groups with a country; the other countries are for single tabs.
	config := func() *Config {
		return &Config{
			Token: strings.Repeat("t", 32), TorSocksPort: TorSocksPort(), AllowLoopback: true,
			Profiles: []Profile{{ID: "tor", Kind: KindTor}},
			Aliases:  map[string]string{"group-1": "tor-de", "group-2": "tor-nl"},
		}
	}
	// The lookup services aren't here, so the site says which exit it was, and
	// this says where that is.
	var asked struct {
		sync.Mutex
		n     map[string]int    // how often, by exit
		place map[string]string // where it seems to be, if not where Tor says
	}
	asked.n, asked.place = map[string]int{}, map[string]string{}
	oldAsk := askExit
	defer func() { askExit = oldAsk }()
	askExit = func(ctx context.Context, dial func(context.Context, string) (net.Conn, error)) exitAnswers {
		c, err := dial(ctx, site.Addr().String())
		if err != nil {
			return exitAnswers{}
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(10 * time.Second))
		c.Write([]byte{1})
		b := make([]byte, 15)
		c.Read(b)
		ip := strings.TrimSpace(string(b))
		asked.Lock()
		defer asked.Unlock()
		asked.n[ip]++
		place := asked.place[ip]
		if place == "" {
			place = countries[ip]
		}
		if place == "silent" {
			return exitAnswers{}
		}
		return exitAnswers{countries: [2]string{place, place}}
	}
	e, err := newEngine(config(), nil, func(s string) { t.Log(s) })
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()

	open := func(id string) (net.Conn, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		return e.dial(ctx, id, site.Addr().String())
	}
	address := func(c net.Conn) (string, error) {
		c.SetDeadline(time.Now().Add(20 * time.Second))
		c.Write([]byte{1})
		b := make([]byte, 15)
		_, err := c.Read(b)
		return strings.TrimSpace(string(b)), err
	}
	visit := func(id string) (string, error) {
		c, err := open(id)
		if err != nil {
			return "", err
		}
		defer c.Close()
		return address(c)
	}

	// All at once, several connections each, for a few rounds.
	type result struct {
		id, ip string
		err    error
	}
	seen := map[string]map[string]bool{}
	for range 3 {
		results := make(chan result)
		n := 0
		for _, id := range []string{"tor-de", "tor-nl", "tor-se", "tor"} {
			for range 6 {
				n++
				go func() {
					ip, err := visit(id)
					results <- result{id, ip, err}
				}()
			}
		}
		for range n {
			r := <-results
			if r.err != nil {
				t.Errorf("%s: %v", r.id, r.err)
				continue
			}
			if want, ok := strings.CutPrefix(r.id, "tor-"); ok && countries[r.ip] != want {
				t.Errorf("%s left from %s (%s)", r.id, r.ip, countries[r.ip])
			}
			if seen[r.id] == nil {
				seen[r.id] = map[string]bool{}
			}
			seen[r.id][r.ip] = true
		}
	}
	t.Logf("addresses: %v", seen)
	for _, id := range []string{"tor-de", "tor-nl", "tor-se"} {
		if len(seen[id]) != 1 {
			t.Errorf("%s had %d addresses, want one", id, len(seen[id]))
		}
	}

	t.Run("a group changes country", func(t *testing.T) {
		if ip, err := visit("group-1"); err != nil || countries[ip] != "de" {
			t.Errorf("group 1: %s, %v", ip, err)
		}
		if ip, err := visit("group-2"); err != nil || countries[ip] != "nl" {
			t.Errorf("group 2: %s, %v", ip, err)
		}
		moved := config()
		moved.Aliases["group-1"] = "tor-se"
		if err := e.apply(moved); err != nil {
			t.Fatal(err)
		}
		if ip, err := visit("group-1"); err != nil || countries[ip] != "se" {
			t.Errorf("group 1, moved: %s, %v", ip, err)
		}
	})

	t.Run("a country for all of Tor", func(t *testing.T) {
		for _, code := range []string{"de", "nl", "se", "nl"} {
			all := config()
			all.Profiles[0].Country = strings.ToUpper(code)
			if err := e.apply(all); err != nil {
				t.Fatal(err)
			}
			if ip, err := visit("tor"); err != nil || countries[ip] != code {
				t.Errorf("Tor in %s: %s, %v", code, ip, err)
			}
			if ip, err := visit("group-1"); err != nil || countries[ip] != "de" {
				t.Errorf("group 1: %s, %v", ip, err)
			}
		}
	})

	t.Run("no exit in the country", func(t *testing.T) {
		if ip, err := visit("tor-fr"); err == nil {
			t.Fatalf("France has no exit, but a page opened from %s", ip)
		} else {
			t.Log(err)
		}
	})

	t.Run("a new config keeps the address", func(t *testing.T) {
		before, _ := visit("tor-nl")
		changed := config()
		changed.Profiles = append(changed.Profiles, Profile{ID: "x", Kind: KindDirect})
		if err := e.apply(changed); err != nil {
			t.Fatal(err)
		}
		if after, err := visit("tor-nl"); err != nil || after != before {
			t.Errorf("%s became %s (%v)", before, after, err)
		}
	})

	t.Run("a site that's down keeps the address", func(t *testing.T) {
		before, _ := visit("tor-nl")
		down := ownAddress(t) + ":1"
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		if c, err := e.dial(ctx, "tor-nl", down); err == nil {
			c.Close()
			t.Error("connected to a port nobody listens on")
		}
		if after, err := visit("tor-nl"); err != nil || after != before {
			t.Errorf("%s became %s (%v)", before, after, err)
		}
	})

	t.Run("new address", func(t *testing.T) {
		s, _ := torExits.get(context.Background())
		s.mu.Lock()
		before := s.current["tor-de"].id
		s.mu.Unlock()
		address, _ := visit("tor-de")
		if err := TorNewIdentity(); err != nil {
			t.Fatal(err)
		}
		waitForTor(t, 5*time.Second, "the circuit to go", func() bool {
			s.mu.Lock()
			defer s.mu.Unlock()
			return s.current["tor-de"] == nil
		})
		if ip, err := visit("tor-de"); err != nil || countries[ip] != "de" || ip == address {
			t.Fatalf("%s became %s, %v", address, ip, err)
		}
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.current["tor-de"].id == before {
			t.Error("still the same circuit")
		}
	})

	t.Run("an exit that's really elsewhere", func(t *testing.T) {
		// As when a new exit has come: nothing is known about any.
		forget := func(places map[string]string) {
			torExits.checkMu.Lock()
			torExits.checks = nil
			torExits.checkMu.Unlock()
			asked.Lock()
			asked.n, asked.place = map[string]int{}, places
			asked.Unlock()
		}
		defer forget(map[string]string{})
		s, _ := torExits.get(context.Background())
		forget(map[string]string{"127.10.1.1": "us"})
		for range 8 {
			s.retire("tor-de", nil)
			if ip, err := visit("tor-de"); err != nil || ip != "127.10.2.1" {
				t.Errorf("Germany: %s, %v", ip, err)
			}
		}
		asked.Lock()
		if asked.n["127.10.1.1"] > 1 || asked.n["127.10.2.1"] != 1 {
			t.Errorf("asked %v, want each once at most", asked.n)
		}
		asked.Unlock()
		forget(map[string]string{"127.10.1.1": "us", "127.10.2.1": "us"})
		if ip, err := visit("tor-se"); err != nil || countries[ip] != "se" {
			t.Errorf("Sweden: %s, %v", ip, err)
		}
		s.retire("tor-de", nil)
		if ip, err := visit("tor-de"); err == nil {
			t.Errorf("no exit is in Germany, but a page opened from %s", ip)
		}
		if got, _ := TorExitCountriesJSON(); strings.Contains(got, `"de"`) {
			t.Errorf("still offered: %s", got)
		}
		// Nobody answers: Tor's file has to do, and the next page doesn't ask again.
		forget(map[string]string{"127.12.1.1": "silent"})
		for range 2 {
			s.retire("tor-se", nil)
			if ip, err := visit("tor-se"); err != nil || countries[ip] != "se" {
				t.Errorf("Sweden, no answers: %s, %v", ip, err)
			}
		}
		asked.Lock()
		if asked.n["127.12.1.1"] != 1 {
			t.Errorf("asked %v, want Sweden once", asked.n)
		}
		asked.Unlock()
	})

	t.Run("the country's only exit goes away", func(t *testing.T) {
		open, err := open("tor-se")
		if err != nil {
			t.Fatal(err)
		}
		defer open.Close()
		lab.stop("se1")
		if ip, err := address(open); err == nil {
			t.Errorf("an open connection went on from %s", ip)
		}
		if ip, err := visit("tor-se"); err == nil {
			t.Errorf("a page opened from %s", ip)
		} else {
			t.Log(err)
		}
		if ip, err := visit("tor-de"); err != nil || countries[ip] != "de" {
			t.Errorf("Germany: %s, %v", ip, err)
		}
	})

	t.Run("the control connection drops", func(t *testing.T) {
		s, _ := torExits.get(context.Background())
		s.ctrl.close()
		<-s.done
		// Without a tab that needs a country: Tor waits for the engine.
		waitForTor(t, 5*time.Second, "a new connection", func() bool {
			torExits.mu.Lock()
			defer torExits.mu.Unlock()
			return torExits.session != nil && torExits.session != s
		})
		for _, id := range []string{"tor", "tor-nl", "tor-de"} {
			ip, err := visit(id)
			// Tor itself may still use a circuit to the exit that just went.
			for try := 0; id == "tor" && err != nil && try < 3; try++ {
				ip, err = visit(id)
			}
			if err != nil || id != "tor" && countries[ip] != id[4:] {
				t.Errorf("%s: %s, %v", id, ip, err)
			}
		}
	})

	t.Run("Tor places streams itself again without countries", func(t *testing.T) {
		defer func(d time.Duration) { releaseAfter = d }(releaseAfter)
		releaseAfter = 0
		cfg := config()
		cfg.Aliases = nil
		if err := e.apply(cfg); err != nil {
			t.Fatal(err)
		}
		ctrl, _ := theTor().control()
		if lines, err := ctrl.command("GETCONF __LeaveStreamsUnattached"); err != nil || lines[0] != "__LeaveStreamsUnattached=0" {
			t.Errorf("%v, %v", lines, err)
		}
		if ip, err := visit("tor"); err != nil {
			t.Errorf("%s, %v", ip, err)
		}
	})

	t.Run("Tor is off", func(t *testing.T) {
		cfg := config()
		cfg.TorSocksPort = 0
		if err := e.apply(cfg); err != nil {
			t.Fatal(err)
		}
		if ip, err := visit("tor-de"); err == nil {
			t.Errorf("a page opened from %s", ip)
		}
	})
}

// ownAddress is this computer's address in its network.
func ownAddress(t *testing.T) string {
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && !n.IP.IsLoopback() {
			return n.IP.String()
		}
	}
	t.Skip("this computer has no address but 127.0.0.1")
	return ""
}

func theTor() *torProcess { return tor }

func waitForTor(t *testing.T, timeout time.Duration, what string, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(timeout); !ok(); time.Sleep(250 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("waited too long for %s: %s", what, TorStatusJSON())
		}
	}
}

// Tor has the list of exits before it has their descriptions, without which it
// can't use them. A country with few exits waits for those.
func TestExitWithoutDescription(t *testing.T) {
	old := describeWait
	describeWait = 2 * time.Second
	defer func() { describeWait = old }()

	const fp = "00112233445566778899AABBCCDDEEFF00112233"
	client, server := net.Pipe()
	defer server.Close()
	var missing atomic.Int32 // how many more questions get no answer
	go func() {
		r := bufio.NewReader(server)
		for {
			line, err := r.ReadString('\n')
			if err != nil {
				return
			}
			if strings.HasPrefix(line, "GETINFO md/id/") && missing.Add(-1) < 0 {
				fmt.Fprintf(server, "250+md/id/%s=\r\nonion-key\r\np accept 443\r\n.\r\n250 OK\r\n", fp)
			} else {
				fmt.Fprint(server, "552 Unrecognized key\r\n")
			}
		}
	}()
	s := &exitSession{done: make(chan struct{})}
	s.ctrl = newTorControl(client, nil, func(string) {}, nil)
	defer s.ctrl.close()
	relays := []*torRelay{{fp: fp, ip: "192.0.2.1"}}
	newList := func() *exitList {
		return &exitList{byCountry: map[string][]*torRelay{"is": relays}, lacking: map[string]time.Time{}}
	}
	look := func(list *exitList, failed map[string]bool) (*torRelay, time.Duration) {
		start := time.Now()
		for {
			r, lacking := s.pickExit(relays, "443", failed)
			if r != nil || !lacking {
				return r, time.Since(start)
			}
			again, err := s.awaitDescription(context.Background(), list, "is")
			if err != nil {
				t.Fatal(err)
			}
			if !again {
				return nil, time.Since(start)
			}
		}
	}

	missing.Store(3)
	if r, _ := look(newList(), nil); r == nil {
		t.Error("the exit wasn't used once Tor had its description")
	}
	missing.Store(1 << 30)
	list := newList()
	if r, took := look(list, nil); r != nil || took < describeWait || took > 3*describeWait {
		t.Errorf("without a description: %v after %v", r, took)
	}
	if _, took := look(list, nil); took > describeWait/2 {
		t.Errorf("the next connection waited %v again", took)
	}
	if _, took := look(newList(), map[string]bool{fp: true}); took > describeWait/2 {
		t.Errorf("waited %v for an exit that was tried already", took)
	}
}

func TestParseRelays(t *testing.T) {
	all, exits := parseRelays(`ns/all=
r one AAAAAAAAAAAAAAAAAAAAAAAAAAA d 2038-01-01 00:00:00 1.2.3.4 443 0
s Exit Fast Running Valid
w Bandwidth=70
r two AAAAAAAAAAAAAAAAAAAAAAAAAAE d 2038-01-01 00:00:00 1.2.3.5 443 0
s BadExit Exit Fast Running Valid
w Bandwidth=70
r three AAAAAAAAAAAAAAAAAAAAAAAAAAI d 2038-01-01 00:00:00 1.2.3.6 443 0
s Exit Fast Valid`)
	if len(all) != 2 || len(exits) != 1 || exits[0].bandwidth != 70 || exits[0].ip != "1.2.3.4" {
		b, _ := json.Marshal(all)
		t.Errorf("%s %v", b, exits)
	}
}

func TestPolicyAllows(t *testing.T) {
	for _, c := range []struct {
		policy, port string
		want         bool
	}{
		{"accept 80,443,6660-6669", "443", true}, {"accept 80,443,6660-6669", "6665", true},
		{"accept 80,443", "8080", false}, {"reject 25,119", "443", true}, {"reject 25,119", "25", false}, {"", "443", false},
	} {
		if got := policyAllows(c.policy, c.port); got != c.want {
			t.Errorf("%q %s = %v", c.policy, c.port, got)
		}
	}
}

// An exit that isn't where Tor's file says is never used for that country, and
// a doubtful one only when there's nothing better.
func TestExitsInAnotherCountry(t *testing.T) {
	old := exitDoubts
	defer func() { exitDoubts = old }()
	exitDoubts = parseExitDoubts("# a comment line\n192.0.2.1 hk wrong\n192.0.2.2 hk unsure\n192.0.2.4 lu unsure\n192.0.2.5 vg wrong\n192.0.2.3 us wrong\n", time.Now())
	countries := map[string]string{"192.0.2.1": "hk", "192.0.2.2": "hk", "192.0.2.3": "hk", "192.0.2.4": "lu", "192.0.2.5": "vg"}
	client, server := net.Pipe()
	defer server.Close()
	go func() {
		r := bufio.NewReader(server)
		for {
			line, err := r.ReadString('\n')
			if err != nil {
				return
			}
			line = strings.TrimSpace(line)
			if line == "GETINFO ns/all" {
				fmt.Fprint(server, "250+ns/all=\r\n")
				for i := 1; i <= 5; i++ {
					id := base64.RawStdEncoding.EncodeToString(bytes.Repeat([]byte{byte(i)}, 20))
					fmt.Fprintf(server, "r e%d %s x 2026-12-31 00:00:00 192.0.2.%d 443 0\r\ns Exit Fast Running Valid\r\nw Bandwidth=1\r\n", i, id, i)
				}
				fmt.Fprint(server, ".\r\n250 OK\r\n")
				continue
			}
			for _, key := range strings.Fields(line)[1:] {
				fmt.Fprintf(server, "250-%s=%s\r\n", key, countries[strings.TrimPrefix(key, "ip-to-country/")])
			}
			fmt.Fprint(server, "250 OK\r\n")
		}
	}()
	s := &exitSession{done: make(chan struct{})}
	s.ctrl = newTorControl(client, nil, func(string) {}, nil)
	defer s.ctrl.close()
	list, err := s.exits()
	if err != nil {
		t.Fatal(err)
	}
	show := func(m map[string][]*torRelay) string {
		out := map[string][]string{}
		for code, relays := range m {
			for _, r := range relays {
				out[code] = append(out[code], r.ip)
			}
		}
		return fmt.Sprint(out)
	}
	if got := show(list.byCountry); got != "map[hk:[192.0.2.3] lu:[192.0.2.4]]" {
		t.Errorf("used: %s", got)
	}
	if got := show(list.unsure); got != "map[hk:[192.0.2.2]]" {
		t.Errorf("only when those fail: %s", got)
	}
}

func TestExitCountriesFile(t *testing.T) {
	// As on the day it was made, whenever this runs.
	doubts := parseExitDoubts(exitCountriesText, time.Time{})
	if len(doubts) < 50 || !strings.Contains(exitCountriesText, "\n# Made on 20") {
		t.Fatalf("only %d exits in exit_countries.txt, or no date", len(doubts))
	}
	for key, doubt := range doubts {
		ip, country, _ := strings.Cut(key, " ")
		if net.ParseIP(ip) == nil || !isCountryCode(country) || country != strings.ToLower(country) || doubt != "wrong" && doubt != "unsure" {
			t.Errorf("%s %s", key, doubt)
		}
	}
}

// Answers from real exits, on 31 December 2026.
func TestJudgeExit(t *testing.T) {
	for _, test := range []struct {
		country, ipinfo, geojs, datacentre, listed string
		want                                       verdict
	}{
		{"hk", "hk", "hk", "HKG", "", exitGood},
		{"hk", "us", "hk", "LAX", "", exitWrong},
		{"hk", "", "hk", "LAX", "wrong", exitWrong},
		{"hk", "", "hk", "LAX", "", exitUnsure},
		{"hk", "", "hk", "SIN", "", exitUnsure},
		{"gb", "", "ro", "OTP", "", exitWrong},
		{"gb", "se", "se", "ARN", "", exitWrong},
		{"us", "", "nl", "AMS", "", exitWrong},
		{"sg", "sg", "us", "SIN", "", exitUnsure},
		{"vn", "vn", "vn", "HKG", "", exitGood},
		{"de", "", "de", "FRA", "", exitGood},
		{"lu", "ch", "lu", "ZRH", "unsure", exitUnsure},
		{"lu", "ch", "ch", "ZRH", "unsure", exitWrong},
		{"lu", "", "lu", "ZRH", "", exitUnsure},
		{"ro", "ro", "ro", "IAD", "", exitUnsure},
		{"de", "", "", "", "wrong", exitUnknown},
		{"de", "", "", "???", "", exitUnknown},
	} {
		got := judgeExit(test.country, exitAnswers{[2]string{test.ipinfo, test.geojs}, test.datacentre}, test.listed)
		if got != test.want {
			t.Errorf("%+v: %d", test, got)
		}
	}
}

func TestOldExitList(t *testing.T) {
	text := "# Made on 2026-12-31 by hand\n192.0.2.1 hk wrong\n"
	made := time.Date(2026, 12, 31, 0, 0, 0, 0, time.UTC)
	if got := parseExitDoubts(text, made.AddDate(0, 5, 0)); len(got) != 1 {
		t.Errorf("after five months: %v", got)
	}
	if got := parseExitDoubts(text, made.AddDate(0, 7, 0)); len(got) != 0 {
		t.Errorf("after seven months: %v", got)
	}
}
