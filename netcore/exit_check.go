package onecore

import (
	"context"
	"crypto/tls"
	_ "embed"
	"errors"
	"io"
	"math"
	"net"
	"net/http"
	"regexp"
	"strings"
	"time"
)

// Whether an exit really is in its country, as sites see it.
//
// Tor's country file is wrong for some exits, and exits come and go, so no list
// made today stays right. So the first time a country's circuit ends at an
// exit, the engine asks through that same circuit which country two lookup
// services see and which of Cloudflare's data centres answers. They see the
// exit's address, as every site does, and nothing about the person or the page.
// If they don't answer, exit_countries.txt and Tor's file have to do.

// verdict is what's known about an exit and the country that Tor's file says.
type verdict int

const (
	exitUnknown verdict = iota
	exitGood
	exitUnsure // some say it's elsewhere: used if nothing better is found
	exitWrong  // never used
)

const (
	// exitCheckLife is how long an exit's verdict counts.
	exitCheckLife = 24 * time.Hour
	// exitSilence is how long an exit isn't asked about again after nobody
	// answered, so pages don't keep waiting if the services are gone.
	exitSilence = 10 * time.Minute
	// exitChecks is how many new exits a connection looks at for a good one.
	exitChecks = 4
	// exitListLife is how long exit_countries.txt can rule exits out. Their
	// addresses may be somewhere else by then.
	exitListLife = 180 * 24 * time.Hour
)

// checkTimeout is how long the questions about one exit may take.
var checkTimeout = 8 * time.Second

// exitAnswers is what the services said, "" for those that didn't answer.
type exitAnswers struct {
	countries  [2]string // from the lookup services, lower case
	datacentre string    // Cloudflare's, as an airport: "HKG"
}

// judgeExit weighs the answers, together with what exit_countries.txt says.
func judgeExit(country string, a exitAnswers, listed string) verdict {
	same, other := 0, 0
	impossible := listed == "wrong"
	for _, c := range a.countries {
		switch c {
		case "":
		case country:
			same++
		default:
			other++
		}
	}
	centre := datacentres[a.datacentre]
	switch {
	case centre == "":
	case centre == country:
		same++
	case farApart(centre, country):
		other++
		impossible = true
	}
	if listed != "" && same+other > 0 {
		other++
	}
	switch {
	case same+other == 0:
		return exitUnknown
	case other > same && (same == 0 || impossible):
		// Where one service still agrees and nothing rules it out, the
		// services differ about the place, as for all exits in Luxembourg.
		return exitWrong
	case other > 0, same < 2:
		return exitUnsure
	}
	return exitGood
}

// farApart reports whether no exit in one country would be sent to a data
// centre in the other. The nearest one is often across a border.
func farApart(a, b string) bool {
	p, ok1 := places[a]
	q, ok2 := places[b]
	if !ok1 || !ok2 {
		return false
	}
	rad := math.Pi / 180
	h := math.Pow(math.Sin((p[0]-q[0])*rad/2), 2) +
		math.Cos(p[0]*rad)*math.Cos(q[0]*rad)*math.Pow(math.Sin((p[1]-q[1])*rad/2), 2)
	return 12742*math.Asin(math.Min(1, math.Sqrt(h))) > 4000
}

var (
	countryAnswer    = regexp.MustCompile(`^\s*([A-Z]{2})\s*$`)
	datacentreAnswer = regexp.MustCompile(`(?m)^colo=([A-Z]{3})$`)
)

// askExit asks the services over connections that dial opens. Changed in tests.
var askExit = func(ctx context.Context, dial func(ctx context.Context, addr string) (net.Conn, error)) exitAnswers {
	ctx, cancel := context.WithTimeout(ctx, checkTimeout)
	defer cancel()
	client := &http.Client{
		Transport: &http.Transport{
			DisableKeepAlives: true,
			TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
			DialContext:       func(ctx context.Context, _, addr string) (net.Conn, error) { return dial(ctx, addr) },
		},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	type answer struct {
		i    int
		text string
	}
	questions := []struct {
		url  string
		want *regexp.Regexp
	}{
		{"https://ipinfo.io/country", countryAnswer},
		{"https://get.geojs.io/v1/ip/country", countryAnswer},
		{"https://www.cloudflare.com/cdn-cgi/trace", datacentreAnswer},
	}
	answers := make(chan answer, len(questions))
	for i, q := range questions {
		go func() {
			text := ""
			if req, err := http.NewRequestWithContext(ctx, "GET", q.url, nil); err == nil {
				if res, err := client.Do(req); err == nil {
					b, _ := io.ReadAll(io.LimitReader(res.Body, 4096))
					res.Body.Close()
					if m := q.want.FindSubmatch(b); m != nil && res.StatusCode == http.StatusOK {
						text = string(m[1])
					}
				}
			}
			answers <- answer{i, text}
		}()
	}
	var out exitAnswers
	var enough <-chan time.Time // the last one doesn't hold the page up for long
	for n := range questions {
		select {
		case a := <-answers:
			if a.i < len(out.countries) {
				out.countries[a.i] = strings.ToLower(a.text)
			} else {
				out.datacentre = a.text
			}
			if n == len(questions)-2 {
				enough = time.After(1500 * time.Millisecond)
			}
		case <-enough:
			return out
		case <-ctx.Done():
			return out
		}
	}
	return out
}

// errCheckEnded means that the circuit went away under a question.
var errCheckEnded = errors.New("the circuit has closed")

// MARK: - The list that comes with the app

//go:embed exit_countries.txt
var exitCountriesText string

// exitDoubts has "wrong" or "unsure" for an address and the country that Tor's
// file gives it: "192.0.2.1 hk". tools/tor_exit_countries.py makes the list.
var exitDoubts = parseExitDoubts(exitCountriesText, time.Now())

func parseExitDoubts(text string, now time.Time) map[string]string {
	doubts := map[string]string{}
	old := false
	if m := regexp.MustCompile(`# Made on (\d{4}-\d\d-\d\d)`).FindStringSubmatch(text); m != nil {
		made, err := time.Parse(time.DateOnly, m[1])
		old = err != nil || now.Sub(made) > exitListLife
	}
	for line := range strings.Lines(text) {
		if f := strings.Fields(line); len(f) == 3 && f[0] != "#" && !old {
			doubts[f[0]+" "+f[1]] = f[2]
		}
	}
	return doubts
}
