package onecore

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// TestRealTorCountries opens the Tor Project's own check page from several
// countries at once over the real Tor network. The test network of
// TestTorCountries is far smaller than that. Runs only when asked for:
// Tunnel tests with app "engine", or ONECORE_REAL_TOR=1.
func TestRealTorCountries(t *testing.T) {
	if os.Getenv("ONECORE_REAL_TOR") == "" {
		t.Skip("set ONECORE_REAL_TOR=1 to use the real Tor network")
	}
	torPath, err := exec.LookPath("tor")
	if err != nil {
		t.Fatal(err)
	}
	// The apps' own country file, which exit_countries.txt is made for.
	geoip, _ := filepath.Abs("../android/app/src/main/assets/tor") // Tor runs in another folder
	if _, err := os.Stat(geoip + "/geoip"); err != nil {
		t.Fatal("run tools/fetch_tor_assets.sh --geoip first")
	}
	// As in the apps after someone chose an exit country for all of Tor.
	if err := StartTor(torPath, t.TempDir(), geoip, "ExitNodes {nl}\nStrictNodes 1"); err != nil {
		t.Fatal(err)
	}
	defer StopTor()
	// A page opened before Tor has connected waits for it.
	early := make(chan error, 1)
	go func() {
		e, err := newEngine(&Config{Token: strings.Repeat("t", 32), TorSocksPort: TorSocksPort()}, nil, func(string) {})
		if err == nil {
			defer e.close()
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Minute)
			defer cancel()
			var c net.Conn
			if c, err = e.dial(ctx, "tor-se", "check.torproject.org:443"); err == nil {
				c.Close()
			}
		}
		early <- err
	}()
	start := time.Now()
	waitForTor(t, 4*time.Minute, "Tor to connect", func() bool { return strings.Contains(TorStatusJSON(), `"progress":100`) })
	t.Logf("connected after %v", time.Since(start).Round(time.Second))

	if err := <-early; err != nil {
		t.Errorf("a page opened early: %v", err)
	}

	// What Tor says meanwhile, shown when something fails.
	ctrl, err := tor.control()
	if err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	var told []string
	watch, err := net.Dial("tcp", ctrl.address)
	if err != nil {
		t.Fatal(err)
	}
	defer watch.Close()
	io.WriteString(watch, "AUTHENTICATE "+ctrl.cookie+"\r\nSETEVENTS CIRC STREAM NOTICE WARN ERR\r\n")
	go func() {
		for r := bufio.NewScanner(watch); r.Scan(); {
			mu.Lock()
			told = append(told, time.Now().Format("05.000 ")+r.Text())
			mu.Unlock()
		}
	}()
	defer func() {
		if t.Failed() {
			mu.Lock()
			defer mu.Unlock()
			t.Log("Tor said:\n" + strings.Join(told, "\n"))
		}
	}()

	from := time.Now()
	countries, err := TorExitCountriesJSON()
	t.Logf("countries after %v: %s %v", time.Since(from).Round(time.Millisecond), countries, err)

	config := func() *Config {
		return &Config{
			Token: strings.Repeat("t", 32), TorSocksPort: TorSocksPort(),
			Profiles: []Profile{{ID: "tor", Kind: KindTor}},
		}
	}
	e, err := newEngine(config(), nil, func(s string) { t.Log(s) })
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	once := func(id string) (string, error) {
		client := http.Client{Timeout: 100 * time.Second, Transport: &http.Transport{
			DisableKeepAlives: true,
			TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
			DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
				return e.dial(ctx, id, addr)
			},
		}}
		res, err := client.Get("https://check.torproject.org/api/ip")
		if err != nil {
			return "", err
		}
		defer res.Body.Close()
		var answer struct {
			IsTor bool
			IP    string
		}
		if err := json.NewDecoder(res.Body).Decode(&answer); err != nil {
			return "", err
		}
		if !answer.IsTor {
			t.Errorf("%s: %s isn't a Tor address", id, answer.IP)
		}
		return answer.IP, nil
	}
	// The site resets a connection now and then.
	visit := func(id string) (string, error) {
		ip, err := once(id)
		for try := 0; try < 3 && err != nil && id != "tor-aq"; try++ {
			time.Sleep(time.Second)
			ip, err = once(id)
		}
		return ip, err
	}
	// Hong Kong had exits that really were in the United States.
	hongKong := map[string]bool{}
	for range 6 {
		ip, err := visit("tor-hk")
		if err != nil {
			t.Errorf("tor-hk: %v", err)
			continue
		}
		hongKong[ip] = true
		if exitDoubts[ip+" hk"] == "wrong" {
			t.Errorf("tor-hk left from %s, which isn't there", ip)
		}
		s, err := torExits.get(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		s.retire("tor-hk", nil)
	}
	t.Logf("tor-hk: %v", hongKong)
	var all sync.WaitGroup
	for _, id := range []string{"tor-de", "tor-se", "tor-nl", "tor-us", "tor"} {
		all.Go(func() {
			for range 3 {
				from := time.Now()
				ip, err := visit(id)
				if err != nil {
					t.Errorf("%s after %v: %v", id, time.Since(from).Round(time.Millisecond), err)
					continue
				}
				lines, _ := ctrl.command("GETINFO ip-to-country/" + ip)
				_, country, _ := strings.Cut(strings.Join(lines, ""), "=")
				t.Logf("%s after %v: %s in %s", id, time.Since(from).Round(time.Millisecond), ip, country)
				// An exit may send from another address than its own, seldom
				// in another country, so that's only noted.
			}
		})
	}
	all.Wait()
	// The setting for all of Tor counts from the moment it's changed. Tor's own
	// ExitNodes doesn't: some circuits of the country before stay in use.
	for _, code := range []string{"de", "nl", "se", "nl", "de", "se", "de", "nl"} {
		if err := TorSetOptions("ExitNodes {" + code + "}\nStrictNodes 1"); err != nil {
			t.Fatal(err)
		}
		cfg := config()
		cfg.Profiles[0].Country = code
		if err := e.apply(cfg); err != nil {
			t.Fatal(err)
		}
		for range 3 {
			ip, err := visit("tor")
			if err != nil {
				t.Logf("all of Tor in %s: %v", code, err)
				continue
			}
			lines, _ := ctrl.command("GETINFO ip-to-country/" + ip)
			_, country, _ := strings.Cut(strings.Join(lines[:1], ""), "=")
			if country != code {
				t.Errorf("all of Tor in %s: %s in %s", code, ip, country)
			} else {
				t.Logf("all of Tor in %s: %s", code, ip)
			}
		}
	}
	if ip, err := visit("tor-aq"); err == nil {
		t.Errorf("Antarctica has no exit, but the page opened from %s", ip)
	}
}

// TestRealTorEveryCountry opens a page from every country that Tor has now, and
// asks from outside Tor which country sites see for the address.
func TestRealTorEveryCountry(t *testing.T) {
	if os.Getenv("ONECORE_REAL_TOR") == "" {
		t.Skip("set ONECORE_REAL_TOR=1 to use the real Tor network")
	}
	torPath, err := exec.LookPath("tor")
	if err != nil {
		t.Fatal(err)
	}
	geoip, _ := filepath.Abs("../android/app/src/main/assets/tor")
	if err := StartTor(torPath, t.TempDir(), geoip, ""); err != nil {
		t.Fatal(err)
	}
	defer StopTor()
	waitForTor(t, 4*time.Minute, "Tor to connect", func() bool { return strings.Contains(TorStatusJSON(), `"progress":100`) })
	e, err := newEngine(&Config{Token: strings.Repeat("t", 32), TorSocksPort: TorSocksPort()}, nil, func(string) {})
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	text, err := TorExitCountriesJSON()
	if err != nil {
		t.Fatal(err)
	}
	var countries []struct {
		Code  string
		Exits int
	}
	if err := json.Unmarshal([]byte(text), &countries); err != nil {
		t.Fatal(err)
	}
	get := func(client *http.Client, url string) string {
		res, err := client.Get(url)
		if err != nil {
			return ""
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(io.LimitReader(res.Body, 200))
		if res.StatusCode != http.StatusOK {
			return ""
		}
		return strings.TrimSpace(string(b))
	}
	direct := &http.Client{Timeout: 15 * time.Second}
	var mu sync.Mutex
	right, opened, wrong := 0, 0, 0
	work := make(chan string)
	var all sync.WaitGroup
	for range 5 {
		all.Go(func() {
			for code := range work {
				through := &http.Client{Timeout: 100 * time.Second, Transport: &http.Transport{
					DisableKeepAlives: true,
					TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
					DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
						return e.dial(ctx, "tor-"+code, addr)
					},
				}}
				from := time.Now()
				ip := get(through, "https://api.ipify.org")
				if ip == "" {
					ip = get(through, "https://api.ipify.org")
				}
				took := time.Since(from).Round(100 * time.Millisecond)
				if net.ParseIP(ip) == nil {
					t.Logf("%s after %v: nothing opened", code, took)
					continue
				}
				a := strings.ToLower(get(direct, "https://ipinfo.io/"+ip+"/country"))
				b := strings.ToLower(get(direct, "https://get.geojs.io/v1/ip/country/"+ip))
				mu.Lock()
				opened++
				note := ""
				switch {
				case a == code && b == code:
					right++
				case a != code && b != code && a+b != "":
					wrong++
					note = " WRONG"
				default:
					note = " sites differ"
				}
				mu.Unlock()
				t.Logf("%s after %v: %s, ipinfo %s, geojs %s, judged %d%s", code, took, ip, a, b, torExits.judged(ip, code), note)
			}
		})
	}
	for _, c := range countries {
		work <- c.Code
	}
	close(work)
	all.Wait()
	t.Logf("%d countries, %d opened a page, right for both services: %d, wrong for both: %d", len(countries), opened, right, wrong)
	if wrong > 0 || opened < len(countries)*3/4 {
		t.Error("too many wrong, or too few opened")
	}
}
