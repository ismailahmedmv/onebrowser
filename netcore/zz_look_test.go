package onecore

import (
	"bufio"
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestLookSelf(t *testing.T) {
	if os.Getenv("ONECORE_REAL_TOR") == "" {
		t.Skip()
	}
	exitDoubtsOld := exitDoubts
	exitDoubts = map[string]string{}
	torPath, _ := exec.LookPath("tor")
	geoip, _ := filepath.Abs("../android/app/src/main/assets/tor")
	if err := StartTor(torPath, t.TempDir(), geoip, ""); err != nil {
		t.Fatal(err)
	}
	defer StopTor()
	waitForTor(t, 4*time.Minute, "Tor", func() bool { return strings.Contains(TorStatusJSON(), `"progress":100`) })
	time.Sleep(20 * time.Second)
	ctx := context.Background()
	s, err := torExits.get(ctx)
	if err != nil {
		t.Fatal(err)
	}
	list, err := s.exits()
	if err != nil {
		t.Fatal(err)
	}
	type job struct {
		code string
		r    *torRelay
	}
	var jobs []job
	var codes []string
	for code := range list.byCountry {
		codes = append(codes, code)
	}
	sort.Strings(codes)
	for _, code := range codes {
		relays := append([]*torRelay(nil), list.byCountry[code]...)
		sort.Slice(relays, func(i, j int) bool { return relays[i].bandwidth > relays[j].bandwidth })
		nets := map[string]int{}
		n := 0
		for _, r := range relays {
			k := r.ip[:strings.LastIndex(r.ip, ".")]
			if nets[k]++; nets[k] > 1 {
				continue
			}
			if n++; n > 7 {
				break
			}
			jobs = append(jobs, job{code, r})
		}
	}
	s.listMu.Lock()
	for _, j := range jobs {
		list.byCountry[j.r.fp] = []*torRelay{j.r}
	}
	s.listMu.Unlock()
	fmt.Println("SELF jobs", len(jobs))
	socks := fmt.Sprintf("127.0.0.1:%d", TorSocksPort())
	work := make(chan job)
	var wg sync.WaitGroup
	for range 10 {
		wg.Go(func() {
			for j := range work {
				key := j.r.fp
				o := &countryOutbound{exits: torExits, socks: socks, key: key, country: key}
				dial := func(ctx context.Context, _, addr string) (net.Conn, error) { return o.Dial(ctx, addr) }
				cl := &http.Client{Timeout: 25 * time.Second, Transport: &http.Transport{DialContext: dial, TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12}}}
				one := func(url, re string) string {
					req, _ := http.NewRequest("GET", url, nil)
					req.Header.Set("User-Agent", "curl/8.5.0")
					res, err := cl.Do(req)
					if err != nil {
						e := err.Error()
						return "err:" + strings.ReplaceAll(e[max(0, len(e)-60):], " ", "_")
					}
					defer res.Body.Close()
					b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<15))
					if m := regexp.MustCompile(re).FindSubmatch(b); m != nil && res.StatusCode == 200 {
						return string(m[1])
					}
					return fmt.Sprint(res.StatusCode)
				}
				start := time.Now()
				colo := one("https://www.cloudflare.com/cdn-cgi/trace", `colo=(\w+)`)
				first := time.Since(start)
				if strings.HasPrefix(colo, "err") {
					fmt.Printf("SELF %s %s share=%d NOANSWER %s\n", j.code, j.r.ip, j.r.bandwidth, colo)
					continue
				}
				// Round trips on an open connection, and to the exit alone.
				http1, name := time.Hour, time.Hour
				if raw, err := o.Dial(ctx, "www.cloudflare.com:80"); err == nil {
					raw.SetDeadline(time.Now().Add(20 * time.Second))
					r := bufio.NewReader(raw)
					for range 5 {
						from := time.Now()
						fmt.Fprint(raw, "HEAD /cdn-cgi/trace HTTP/1.1\r\nHost: www.cloudflare.com\r\n\r\n")
						res, err := http.ReadResponse(r, &http.Request{Method: "HEAD"})
						if err != nil {
							break
						}
						res.Body.Close()
						http1 = min(http1, time.Since(from))
					}
					raw.Close()
				}
				fmt.Printf("SELF %s %s known=%s colo=%s first=%dms http=%d name=%d diff=%d ipinfo=%s ipwho=%s ipapi=%s ipapico=%s geojs=%s\n", j.code, j.r.ip, exitDoubtsOld[j.r.ip+" "+j.code], colo,
					first.Milliseconds(), http1.Milliseconds(), name.Milliseconds(), (http1 - name).Milliseconds(),
					one("https://ipinfo.io/country", `^\s*([A-Z]{2})\s*$`), one("https://ipwho.is/?fields=country_code", `"([A-Z]{2})"`),
					one("http://ip-api.com/line/?fields=countryCode", `^\s*([A-Z]{2})\s*$`), one("https://ipapi.co/country/", `^\s*([A-Z]{2})\s*$`), one("https://get.geojs.io/v1/ip/country", `^\s*([A-Z]{2})\s*$`))
			}
		})
	}
	for _, j := range jobs {
		work <- j
	}
	close(work)
	wg.Wait()
}
