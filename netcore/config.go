// Package onecore is One Browser's network engine. It runs a small proxy on
// 127.0.0.1 that the app's web views use. Each request is sent through the
// profile the web view asked for: straight out (with private DNS), or through
// the user's own SOCKS5, HTTP, HTTPS, SSH or VLESS/Reality server, or Tor.
//
// The same engine is built for iOS (xcframework) and Android (.aar) with
// gomobile, so the exported API uses only strings, ints, bools and errors.
package onecore

import (
	"encoding/json"
	"fmt"
	"strings"
)

// AppUser is the sign-in name that means "the app-wide profile".
const AppUser = "app"

// Profile kinds.
const (
	KindDirect = "direct"
	KindSOCKS5 = "socks5"
	KindHTTP   = "http"
	KindHTTPS  = "https"
	KindSSH    = "ssh"
	KindVLESS  = "vless"
	KindTor    = "tor"
)

// Config is everything the engine needs. The app sends it as JSON.
type Config struct {
	// Token is the password the web views give the local proxy. The app makes
	// a new random one each launch, so other apps can't use the proxy.
	Token    string    `json:"token"`
	Profiles []Profile `json:"profiles"`
	DNS      DNSConfig `json:"dns"`
	// Rules send a site through a given profile whatever profile the web view
	// asked for (split tunnelling). The first match wins.
	Rules []Rule `json:"rules,omitempty"`
	// TorSocksPort is where the app's Tor listens, 0 when Tor is off.
	TorSocksPort int `json:"torSocksPort,omitempty"`
	// AppProfile is the profile used when a web view signs in as "app".
	// Android uses it on WebViews that can't keep one profile per tab.
	AppProfile string `json:"appProfile,omitempty"`
	// Aliases are extra sign-in names, such as one per tab group, each
	// standing for a profile id or "app". Changing a group's country then
	// only changes this map: its web views keep signing in the same way.
	Aliases map[string]string `json:"aliases,omitempty"`
	// AllowLoopback lets requests reach 127.0.0.1. Only for tests.
	AllowLoopback bool `json:"allowLoopback,omitempty"`
}

// Profile is one way out to the internet.
type Profile struct {
	ID   string `json:"id"`
	Name string `json:"name,omitempty"`
	// Country is only shown, except for a Tor profile: its traffic leaves
	// Tor in that country or not at all. Several can differ (tor_countries.go).
	Country string `json:"country,omitempty"`
	Kind    string `json:"kind"`

	Host     string `json:"host,omitempty"`
	Port     int    `json:"port,omitempty"`
	Username string `json:"username,omitempty"`
	Password string `json:"password,omitempty"`

	// HTTPS proxies: the name to check on the proxy's certificate when it
	// differs from Host.
	SNI string `json:"sni,omitempty"`

	// SSH: the server's key, pinned as "SHA256:..." the first time the user
	// trusts it, and an optional private key in OpenSSH or PEM form.
	SSHHostKey       string `json:"sshHostKey,omitempty"`
	SSHPrivateKey    string `json:"sshPrivateKey,omitempty"`
	SSHKeyPassphrase string `json:"sshKeyPassphrase,omitempty"`

	VLESS *VLESSConfig `json:"vless,omitempty"`

	// Bypass lists sites that skip this profile and go straight out.
	Bypass []string `json:"bypass,omitempty"`
}

// VLESSConfig holds a VLESS server's settings, usually from a vless:// link.
type VLESSConfig struct {
	UUID        string `json:"uuid"`
	Flow        string `json:"flow,omitempty"`     // e.g. xtls-rprx-vision
	Security    string `json:"security,omitempty"` // reality, tls or none
	SNI         string `json:"sni,omitempty"`
	Fingerprint string `json:"fp,omitempty"`  // uTLS fingerprint, e.g. chrome
	PublicKey   string `json:"pbk,omitempty"` // Reality public key
	ShortID     string `json:"sid,omitempty"`
	SpiderX     string `json:"spx,omitempty"`
	Network     string `json:"type,omitempty"` // tcp, ws, grpc, xhttp
	Path        string `json:"path,omitempty"`
	HostHeader  string `json:"hostHeader,omitempty"`
	ServiceName string `json:"serviceName,omitempty"`
	ALPN        string `json:"alpn,omitempty"`
	// Encryption is VLESS encryption, "none" unless the server sets one.
	Encryption string `json:"encryption,omitempty"`
	// Mldsa65Verify is Reality's optional post-quantum check ("pqv" in links).
	Mldsa65Verify string `json:"pqv,omitempty"`
}

// Rule sends sites matching Site (a domain and its subdomains) through
// ProfileID. ProfileID "direct" sends them straight out.
type Rule struct {
	Site      string `json:"site"`
	ProfileID string `json:"profileId"`
}

// DNSConfig chooses how names are looked up for traffic that goes straight
// out. Traffic through a proxy, server or Tor is looked up at the far end.
type DNSConfig struct {
	// Mode is "system" or "doh".
	Mode string `json:"mode"`
	// URL is the DNS-over-HTTPS address, e.g. https://dns.quad9.net/dns-query.
	URL string `json:"url,omitempty"`
	// Bootstrap holds the DoH server's IP addresses so its own name needs no
	// lookup. Empty means look it up once with the system resolver.
	Bootstrap []string `json:"bootstrap,omitempty"`
}

// ParseConfig reads and checks the app's JSON. A profile that isn't complete
// is let through, so it can't hold up the rest of the config; the engine
// refuses that profile's traffic instead.
func ParseConfig(data string) (*Config, error) {
	var c Config
	if err := json.Unmarshal([]byte(data), &c); err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	if err := c.check(); err != nil {
		return nil, err
	}
	return &c, nil
}

// Validate reports the first thing wrong with the config, incomplete
// profiles included.
func (c *Config) Validate() error {
	if err := c.check(); err != nil {
		return err
	}
	for i := range c.Profiles {
		p := &c.Profiles[i]
		if err := p.validate(); err != nil {
			return fmt.Errorf("config: profile %q: %w", p.Name+" ("+p.ID+")", err)
		}
	}
	return nil
}

// check reports what makes the whole config unusable.
func (c *Config) check() error {
	if len(c.Token) < 16 {
		return fmt.Errorf("config: token too short")
	}
	seen := map[string]bool{}
	// Always there, listed or not (torCountryProfiles).
	for id := range torCountryProfiles {
		seen[id] = true
	}
	for i := range c.Profiles {
		p := &c.Profiles[i]
		if p.ID == "" || p.ID == AppUser || strings.ContainsAny(p.ID, ":@ ") {
			return fmt.Errorf("config: profile %d has a bad id %q", i, p.ID)
		}
		if seen[p.ID] {
			return fmt.Errorf("config: two profiles have the id %q", p.ID)
		}
		if p.ID == KindDirect && p.Kind != KindDirect {
			// Traffic for "direct" always goes straight out.
			return fmt.Errorf("config: the profile %q can't use a server", p.ID)
		}
		seen[p.ID] = true
	}
	if c.AppProfile != "" && !seen[c.AppProfile] {
		return fmt.Errorf("config: app profile %q is unknown", c.AppProfile)
	}
	for name, target := range c.Aliases {
		if name == "" || name == AppUser || seen[name] || strings.ContainsAny(name, ":@ ") {
			return fmt.Errorf("config: bad alias %q", name)
		}
		if target != AppUser && !seen[target] {
			return fmt.Errorf("config: alias %q names unknown profile %q", name, target)
		}
	}
	for _, r := range c.Rules {
		if r.ProfileID != KindDirect && !seen[r.ProfileID] {
			return fmt.Errorf("config: rule for %q names unknown profile %q", r.Site, r.ProfileID)
		}
	}
	switch c.DNS.Mode {
	case "", "system":
	case "doh":
		if !strings.HasPrefix(c.DNS.URL, "https://") {
			return fmt.Errorf("config: private DNS address must start with https://")
		}
	default:
		return fmt.Errorf("config: unknown DNS mode %q", c.DNS.Mode)
	}
	return nil
}

// torCountryProfiles are Tor with an exit country, "tor-de" for Germany. Every
// config has them all, so an app only needs the id: for a tab group, a rule,
// the default, or a web view's sign-in name.
var torCountryProfiles = func() map[string]*Profile {
	all := map[string]*Profile{}
	for a := 'a'; a <= 'z'; a++ {
		for b := 'a'; b <= 'z'; b++ {
			code := string(a) + string(b)
			all[KindTor+"-"+code] = &Profile{ID: KindTor + "-" + code, Kind: KindTor, Country: code}
		}
	}
	return all
}()

// usesTorCountry reports whether the config itself names one of them, or has
// a country for all of Tor.
func (c *Config) usesTorCountry() bool {
	for i := range c.Profiles {
		if c.Profiles[i].torCountry() != "" {
			return true
		}
	}
	ids := []string{c.AppProfile}
	for _, id := range c.Aliases {
		ids = append(ids, id)
	}
	for _, r := range c.Rules {
		ids = append(ids, r.ProfileID)
	}
	for _, id := range ids {
		if torCountryProfiles[id] != nil {
			return true
		}
	}
	return false
}

// torCountry is where a Tor profile's traffic has to leave Tor, "" if anywhere.
func (p *Profile) torCountry() string {
	if p.Kind != KindTor {
		return ""
	}
	return strings.ToLower(p.Country)
}

func (p *Profile) validate() error {
	needServer := func() error {
		if p.Host == "" {
			return fmt.Errorf("server address is missing")
		}
		if p.Port <= 0 || p.Port > 65535 {
			return fmt.Errorf("port %d is not valid", p.Port)
		}
		return nil
	}
	switch p.Kind {
	case KindDirect:
		return nil
	case KindTor:
		if p.Country != "" && !isCountryCode(p.Country) {
			return fmt.Errorf("%q isn't a country code", p.Country)
		}
		return nil
	case KindSOCKS5, KindHTTP, KindHTTPS:
		return needServer()
	case KindSSH:
		if err := needServer(); err != nil {
			return err
		}
		if p.Username == "" {
			return fmt.Errorf("SSH user name is missing")
		}
		if p.Password == "" && p.SSHPrivateKey == "" {
			return fmt.Errorf("SSH needs a password or a key")
		}
		return nil
	case KindVLESS:
		if err := needServer(); err != nil {
			return err
		}
		if p.VLESS == nil || p.VLESS.UUID == "" {
			return fmt.Errorf("VLESS user ID is missing")
		}
		if p.VLESS.Security == "reality" && p.VLESS.PublicKey == "" {
			return fmt.Errorf("Reality public key is missing")
		}
		return nil
	default:
		return fmt.Errorf("unknown kind %q", p.Kind)
	}
}

// matchSite reports whether host is site or one of its subdomains.
func matchSite(host, site string) bool {
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	site = strings.TrimPrefix(strings.TrimSuffix(strings.ToLower(strings.TrimSpace(site)), "."), "*.")
	if site == "" {
		return false
	}
	return host == site || strings.HasSuffix(host, "."+site)
}
