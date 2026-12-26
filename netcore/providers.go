package onecore

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Accounts the user already has with a proxy or VPN service. Each function
// returns a JSON list of Profiles (without ids) that the app saves. Nothing
// here ever uses a server the user didn't bring.

var providerClient = &http.Client{Timeout: 20 * time.Second}

// Base addresses, changed in tests.
var (
	webshareAPI = "https://proxy.webshare.io/api/v2"
	nordAPI     = "https://api.nordvpn.com/v1"
)

// WebshareProxies lists the proxies in the user's Webshare plan, using their
// API key (Webshare dashboard > API keys).
func WebshareProxies(apiKey string) (string, error) {
	profiles, err := webshareProxies(context.Background(), strings.TrimSpace(apiKey))
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(profiles)
	return string(b), err
}

type webshareProxy struct {
	ID           string `json:"id"`
	Username     string `json:"username"`
	Password     string `json:"password"`
	ProxyAddress string `json:"proxy_address"`
	Port         int    `json:"port"`
	Valid        bool   `json:"valid"`
	CountryCode  string `json:"country_code"`
	City         string `json:"city_name"`
}

func webshareProxies(ctx context.Context, apiKey string) ([]Profile, error) {
	if apiKey == "" {
		return nil, errors.New("enter your Webshare API key")
	}
	var out []Profile
	for _, mode := range []string{"direct", "backbone"} {
		next := webshareAPI + "/proxy/list/?mode=" + mode + "&page=1&page_size=100"
		for page := 0; next != "" && page < 10; page++ {
			var body struct {
				Next    *string         `json:"next"`
				Results []webshareProxy `json:"results"`
			}
			status, err := getJSON(ctx, next, map[string]string{"Authorization": "Token " + apiKey}, &body)
			if status == http.StatusUnauthorized || status == http.StatusForbidden {
				return nil, errors.New("Webshare didn't accept the API key")
			}
			if status == http.StatusBadRequest && mode == "direct" {
				// Residential plans only list proxies in backbone mode.
				break
			}
			if err != nil {
				return nil, fmt.Errorf("couldn't get the Webshare list: %w", err)
			}
			for _, w := range body.Results {
				if !w.Valid && w.ProxyAddress != "" {
					continue
				}
				host := w.ProxyAddress
				if host == "" {
					host = "p.webshare.io"
				}
				name := "Webshare"
				if w.City != "" {
					name += " " + w.City
				}
				if w.CountryCode != "" {
					name += " (" + strings.ToUpper(w.CountryCode) + ")"
				}
				out = append(out, Profile{
					Kind: KindSOCKS5, Name: name, Country: strings.ToUpper(w.CountryCode),
					Host: host, Port: w.Port, Username: w.Username, Password: w.Password,
				})
			}
			next = ""
			if body.Next != nil {
				// Only the page is taken from the answer: the API key goes to
				// Webshare's own address and nowhere else.
				u, err := url.Parse(*body.Next)
				if err != nil {
					return nil, errors.New("couldn't get the Webshare list: bad next page")
				}
				if u.RawQuery != "" {
					next = webshareAPI + "/proxy/list/?" + u.RawQuery
				}
			}
		}
		if len(out) > 0 {
			break
		}
	}
	if len(out) == 0 {
		return nil, errors.New("your Webshare plan has no proxies yet")
	}
	return out, nil
}

// nordSocks are NordVPN's SOCKS5 servers (support.nordvpn.com, qBittorrent guide).
var nordSocks = []struct{ host, country, city string }{
	{"amsterdam.nl.socks.nordhold.net", "NL", "Amsterdam"},
	{"atlanta.us.socks.nordhold.net", "US", "Atlanta"},
	{"chicago.us.socks.nordhold.net", "US", "Chicago"},
	{"dallas.us.socks.nordhold.net", "US", "Dallas"},
	{"los-angeles.us.socks.nordhold.net", "US", "Los Angeles"},
	{"new-york.us.socks.nordhold.net", "US", "New York"},
	{"phoenix.us.socks.nordhold.net", "US", "Phoenix"},
	{"san-francisco.us.socks.nordhold.net", "US", "San Francisco"},
	{"stockholm.se.socks.nordhold.net", "SE", "Stockholm"},
}

// NordVPNSocksServers returns NordVPN's SOCKS5 servers for the user's service
// credentials (Nord Account > NordVPN > Set up NordVPN manually).
func NordVPNSocksServers(username, password string) (string, error) {
	if username == "" || password == "" {
		return "", errors.New("enter your NordVPN service user name and password")
	}
	var out []Profile
	for _, s := range nordSocks {
		out = append(out, Profile{
			Kind: KindSOCKS5, Name: "NordVPN " + s.city, Country: s.country,
			Host: s.host, Port: 1080, Username: username, Password: password,
		})
	}
	b, err := json.Marshal(out)
	return string(b), err
}

// NordVPNHTTPSServers asks NordVPN for its least busy HTTPS proxy servers in a
// country (two-letter code), for the same service credentials. HTTPS proxies
// cover many more countries than SOCKS5.
func NordVPNHTTPSServers(username, password, country string, limit int) (string, error) {
	if username == "" || password == "" {
		return "", errors.New("enter your NordVPN service user name and password")
	}
	profiles, err := nordHTTPS(context.Background(), username, password, strings.ToUpper(country), limit)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(profiles)
	return string(b), err
}

func nordHTTPS(ctx context.Context, username, password, country string, limit int) ([]Profile, error) {
	if limit <= 0 || limit > 20 {
		limit = 3
	}
	var countries []struct {
		ID   int    `json:"id"`
		Code string `json:"code"`
		Name string `json:"name"`
	}
	if _, err := getJSON(ctx, nordAPI+"/servers/countries", nil, &countries); err != nil {
		return nil, fmt.Errorf("couldn't get NordVPN's countries: %w", err)
	}
	id, name := 0, ""
	for _, c := range countries {
		if strings.EqualFold(c.Code, country) {
			id, name = c.ID, c.Name
		}
	}
	if id == 0 {
		return nil, fmt.Errorf("NordVPN has no servers in %s", country)
	}
	q := url.Values{}
	q.Set("filters[country_id]", strconv.Itoa(id))
	q.Set("filters[servers_technologies][identifier]", "proxy_ssl")
	q.Set("limit", strconv.Itoa(limit))
	var servers []struct {
		Hostname  string `json:"hostname"`
		Load      int    `json:"load"`
		Locations []struct {
			Country struct {
				City struct {
					Name string `json:"name"`
				} `json:"city"`
			} `json:"country"`
		} `json:"locations"`
	}
	if _, err := getJSON(ctx, nordAPI+"/servers/recommendations?"+q.Encode(), nil, &servers); err != nil {
		return nil, fmt.Errorf("couldn't get NordVPN's servers: %w", err)
	}
	var out []Profile
	for _, s := range servers {
		if s.Hostname == "" {
			continue
		}
		label := name
		if len(s.Locations) > 0 && s.Locations[0].Country.City.Name != "" {
			label = s.Locations[0].Country.City.Name
		}
		out = append(out, Profile{
			Kind: KindHTTPS, Name: fmt.Sprintf("NordVPN %s %s", label, strings.SplitN(s.Hostname, ".", 2)[0]),
			Country: country, Host: s.Hostname, Port: 89, Username: username, Password: password,
		})
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("NordVPN has no proxy servers in %s right now", country)
	}
	return out, nil
}

// PIASocksServers returns Private Internet Access's SOCKS5 server for the
// proxy credentials made in PIA's Client Control Panel (not the account login).
// PIA runs SOCKS5 in the Netherlands only.
func PIASocksServers(username, password string) (string, error) {
	if username == "" || password == "" {
		return "", errors.New("enter the SOCKS5 user name and password from PIA's Client Control Panel")
	}
	out := []Profile{{
		Kind: KindSOCKS5, Name: "PIA Netherlands", Country: "NL",
		Host: "proxy-nl.privateinternetaccess.com", Port: 1080, Username: username, Password: password,
	}}
	b, err := json.Marshal(out)
	return string(b), err
}

func getJSON(ctx context.Context, u string, headers map[string]string, v any) (int, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return 0, err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "OneBrowser/"+Version)
	for k, val := range headers {
		req.Header.Set(k, val)
	}
	resp, err := providerClient.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		io.Copy(io.Discard, io.LimitReader(resp.Body, 64*1024))
		return resp.StatusCode, fmt.Errorf("server answered %s", resp.Status)
	}
	return resp.StatusCode, json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(v)
}
