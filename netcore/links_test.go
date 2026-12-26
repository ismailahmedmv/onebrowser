package onecore

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestParseLink(t *testing.T) {
	cases := []struct {
		in   string
		want Profile
	}{
		{"socks5://u:p%40ss@1.2.3.4:1080#Home", Profile{Kind: KindSOCKS5, Name: "Home", Host: "1.2.3.4", Port: 1080, Username: "u", Password: "p@ss"}},
		{"socks://example.com", Profile{Kind: KindSOCKS5, Name: "example.com", Host: "example.com", Port: 1080}},
		{"http://user:pw@proxy.example:3128", Profile{Kind: KindHTTP, Name: "proxy.example", Host: "proxy.example", Port: 3128, Username: "user", Password: "pw"}},
		{"https://user:pw@de1.nordvpn.com:89", Profile{Kind: KindHTTPS, Name: "de1.nordvpn.com", Host: "de1.nordvpn.com", Port: 89, Username: "user", Password: "pw"}},
		{"ssh://me@vps.example:2222", Profile{Kind: KindSSH, Name: "vps.example", Host: "vps.example", Port: 2222, Username: "me"}},
		{"203.0.113.7:5868:abcd:efgh", Profile{Kind: KindSOCKS5, Name: "203.0.113.7", Host: "203.0.113.7", Port: 5868, Username: "abcd", Password: "efgh"}},
		{"[2001:db8::1]:1080", Profile{Kind: KindSOCKS5, Name: "2001:db8::1", Host: "2001:db8::1", Port: 1080}},
	}
	for _, c := range cases {
		out, err := ParseLink(c.in)
		if err != nil {
			t.Fatalf("%s: %v", c.in, err)
		}
		var got Profile
		json.Unmarshal([]byte(out), &got)
		if fmt.Sprint(got) != fmt.Sprint(c.want) {
			t.Errorf("%s:\n got %+v\nwant %+v", c.in, got, c.want)
		}
	}

	out, err := ParseLink("vless://" + testUUID + "@vps.example:443?type=ws&security=tls&path=%2Fws&host=cdn.example#WS")
	if err != nil {
		t.Fatal(err)
	}
	var v Profile
	json.Unmarshal([]byte(out), &v)
	if v.VLESS.Network != "ws" || v.VLESS.Path != "/ws" || v.VLESS.SNI != "vps.example" || v.VLESS.HostHeader != "cdn.example" {
		t.Fatalf("vless ws: %+v", v.VLESS)
	}
	if _, err := newVLESSOutbound(&v, nil, nil); err != nil {
		t.Fatal(err)
	}

	for _, bad := range []string{"", "ftp://x", "vless://x@host", "vless://host:443", "host", "host:99999", "vless://" + testUUID + "@h:443?security=reality"} {
		if _, err := ParseLink(bad); err == nil {
			t.Errorf("%q: want an error", bad)
		}
	}
}

func TestConfigValidation(t *testing.T) {
	bad := []string{
		`{"token":"short"}`,
		`{"token":"0123456789abcdef0","profiles":[{"id":"a","kind":"socks5"}]}`,
		`{"token":"0123456789abcdef0","profiles":[{"id":"a","kind":"direct"},{"id":"a","kind":"direct"}]}`,
		`{"token":"0123456789abcdef0","profiles":[{"id":"a:b","kind":"direct"}]}`,
		`{"token":"0123456789abcdef0","profiles":[{"id":"s","kind":"ssh","host":"h","port":22,"username":"u"}]}`,
		`{"token":"0123456789abcdef0","rules":[{"site":"x.com","profileId":"nope"}]}`,
		`{"token":"0123456789abcdef0","dns":{"mode":"doh","url":"http://plain"}}`,
		`{"token":"0123456789abcdef0","profiles":[{"id":"a","kind":"warp"}]}`,
	}
	for _, b := range bad {
		if ValidateConfig(b) == "" {
			t.Errorf("accepted %s", b)
		}
	}
	if msg := ValidateConfig(`{"token":"0123456789abcdef0","profiles":[{"id":"a","kind":"direct"}],"rules":[{"site":"x.com","profileId":"direct"}],"dns":{"mode":"doh","url":"https://dns.quad9.net/dns-query"}}`); msg != "" {
		t.Error(msg)
	}
}

func TestMatchSite(t *testing.T) {
	for _, c := range []struct {
		host, site string
		want       bool
	}{
		{"bbc.co.uk", "bbc.co.uk", true},
		{"www.bbc.co.uk", "bbc.co.uk", true},
		{"WWW.BBC.CO.UK.", "*.bbc.co.uk", true},
		{"notbbc.co.uk", "bbc.co.uk", false},
		{"bbc.co.uk", "", false},
	} {
		if got := matchSite(c.host, c.site); got != c.want {
			t.Errorf("matchSite(%q,%q)=%v", c.host, c.site, got)
		}
	}
}

func TestDNSPresetsAreValid(t *testing.T) {
	var presets []DNSPreset
	if err := json.Unmarshal([]byte(DNSPresetsJSON()), &presets); err != nil || len(presets) < 6 {
		t.Fatalf("%v %d", err, len(presets))
	}
	for _, p := range presets {
		if !strings.HasPrefix(p.URL, "https://") || len(p.Bootstrap) == 0 {
			t.Errorf("%s: %+v", p.ID, p)
		}
		if _, err := newDoHResolver(p.URL, p.Bootstrap, nil); err != nil {
			t.Errorf("%s: %v", p.ID, err)
		}
	}
}

func TestWebshare(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Token good" {
			w.WriteHeader(401)
			return
		}
		if r.URL.Query().Get("mode") != "direct" {
			t.Errorf("mode %s", r.URL.Query().Get("mode"))
		}
		if r.URL.Query().Get("page") == "1" {
			next := "http://" + r.Host + r.URL.Path + "?mode=direct&page=2&page_size=100"
			fmt.Fprintf(w, `{"next":%q,"results":[{"id":"1","username":"u","password":"p","proxy_address":"1.2.3.4","port":6000,"valid":true,"country_code":"de","city_name":"Berlin"},{"id":"2","proxy_address":"5.6.7.8","port":1,"valid":false}]}`, next)
			return
		}
		fmt.Fprint(w, `{"next":null,"results":[{"id":"3","username":"u","password":"p","proxy_address":"9.9.9.9","port":6001,"valid":true,"country_code":"US","city_name":""}]}`)
	}))
	defer srv.Close()
	old := webshareAPI
	webshareAPI = srv.URL
	defer func() { webshareAPI = old }()

	out, err := WebshareProxies("good")
	if err != nil {
		t.Fatal(err)
	}
	var ps []Profile
	json.Unmarshal([]byte(out), &ps)
	if len(ps) != 2 || ps[0].Name != "Webshare Berlin (DE)" || ps[0].Country != "DE" || ps[0].Kind != KindSOCKS5 || ps[1].Host != "9.9.9.9" {
		t.Fatalf("%+v", ps)
	}
	if _, err := WebshareProxies("bad"); err == nil || !strings.Contains(err.Error(), "API key") {
		t.Fatalf("bad key: %v", err)
	}
}

func TestNordVPN(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/servers/countries":
			fmt.Fprint(w, `[{"id":81,"code":"DE","name":"Germany"},{"id":228,"code":"US","name":"United States"}]`)
		case "/servers/recommendations":
			if r.URL.Query().Get("filters[country_id]") != "81" || r.URL.Query().Get("filters[servers_technologies][identifier]") != "proxy_ssl" {
				t.Errorf("query %s", r.URL.RawQuery)
			}
			fmt.Fprint(w, `[{"hostname":"de1001.nordvpn.com","load":10,"locations":[{"country":{"city":{"name":"Frankfurt"}}}]}]`)
		}
	}))
	defer srv.Close()
	old := nordAPI
	nordAPI = srv.URL
	defer func() { nordAPI = old }()

	out, err := NordVPNHTTPSServers("u", "p", "de", 3)
	if err != nil {
		t.Fatal(err)
	}
	var ps []Profile
	json.Unmarshal([]byte(out), &ps)
	if len(ps) != 1 || ps[0].Kind != KindHTTPS || ps[0].Port != 89 || ps[0].Name != "NordVPN Frankfurt de1001" {
		t.Fatalf("%+v", ps)
	}
	if _, err := NordVPNHTTPSServers("u", "p", "zz", 3); err == nil {
		t.Fatal("unknown country worked")
	}
	out, _ = NordVPNSocksServers("u", "p")
	json.Unmarshal([]byte(out), &ps)
	if len(ps) != 9 || ps[0].Port != 1080 {
		t.Fatalf("socks: %d", len(ps))
	}
	out, _ = PIASocksServers("x1234", "p")
	json.Unmarshal([]byte(out), &ps)
	if len(ps) != 1 || ps[0].Country != "NL" {
		t.Fatalf("pia: %+v", ps)
	}
}
