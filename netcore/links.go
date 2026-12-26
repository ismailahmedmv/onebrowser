package onecore

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"strconv"
	"strings"
)

// ParseLink reads a server the user pasted or scanned and returns a Profile
// as JSON, without an id. It understands:
//
//	vless://uuid@host:port?security=reality&sni=...&pbk=...&sid=...#Name
//	socks5://user:pass@host:port, socks://..., http://..., https://...
//	ssh://user:pass@host:port
//	host:port:user:pass (the form Webshare and others download)
func ParseLink(link string) (string, error) {
	p, err := parseLink(link)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(p)
	return string(b), err
}

// errBadPort doesn't repeat what was there: in a line with its parts in
// another order, that is the password.
var errBadPort = errors.New("the port is not a number from 1 to 65535")

func parseLink(link string) (*Profile, error) {
	link = strings.TrimSpace(link)
	if link == "" {
		return nil, errors.New("nothing to read")
	}
	if !strings.Contains(link, "://") {
		return parseColonForm(link)
	}
	u, err := url.Parse(link)
	if err != nil {
		// Go's error repeats the link, with its password.
		return nil, errors.New("couldn't read the link: it isn't written like a web address")
	}
	host := u.Hostname()
	if host == "" {
		return nil, errors.New("the link has no server address")
	}
	p := &Profile{Host: host, Name: u.Fragment}
	if u.User != nil {
		p.Username = u.User.Username()
		p.Password, _ = u.User.Password()
	}
	port := 0
	if s := u.Port(); s != "" {
		port, err = strconv.Atoi(s)
		if err != nil || port <= 0 || port > 65535 {
			return nil, errBadPort
		}
	}
	q := u.Query()
	switch strings.ToLower(u.Scheme) {
	case "socks", "socks5", "socks5h":
		p.Kind = KindSOCKS5
		p.Port = orDefault(port, 1080)
	case "http":
		p.Kind = KindHTTP
		p.Port = orDefault(port, 8080)
	case "https":
		p.Kind = KindHTTPS
		p.Port = orDefault(port, 443)
		p.SNI = q.Get("sni")
	case "ssh":
		p.Kind = KindSSH
		p.Port = orDefault(port, 22)
		p.SSHHostKey = q.Get("hostkey")
	case "vless":
		p.Kind = KindVLESS
		if port == 0 {
			return nil, errors.New("the VLESS link has no port")
		}
		p.Port = port
		p.Username, p.Password = "", ""
		v := &VLESSConfig{
			UUID:          u.User.Username(),
			Flow:          q.Get("flow"),
			Security:      strings.ToLower(q.Get("security")),
			SNI:           q.Get("sni"),
			Fingerprint:   q.Get("fp"),
			PublicKey:     q.Get("pbk"),
			ShortID:       q.Get("sid"),
			SpiderX:       q.Get("spx"),
			Network:       strings.ToLower(q.Get("type")),
			Path:          q.Get("path"),
			HostHeader:    q.Get("host"),
			ServiceName:   q.Get("serviceName"),
			ALPN:          q.Get("alpn"),
			Encryption:    q.Get("encryption"),
			Mldsa65Verify: q.Get("pqv"),
		}
		if u.User == nil || v.UUID == "" {
			return nil, errors.New("the VLESS link has no user ID")
		}
		if v.SNI == "" && v.Security != "" && v.Security != "none" {
			v.SNI = host
		}
		p.VLESS = v
	default:
		return nil, fmt.Errorf("links starting %s:// aren't supported", u.Scheme)
	}
	if p.Name == "" {
		p.Name = host
	}
	if p.Kind == KindSSH {
		// The user can add a password or key after pasting.
		return p, nil
	}
	return p, p.validate()
}

// parseColonForm reads host:port or host:port:user:pass as a SOCKS5 server.
func parseColonForm(s string) (*Profile, error) {
	parts := strings.Split(s, ":")
	var host, portStr, user, pass string
	switch len(parts) {
	case 2:
		host, portStr = parts[0], parts[1]
	case 4:
		host, portStr, user, pass = parts[0], parts[1], parts[2], parts[3]
	default:
		// Maybe "[v6]:port".
		h, p, err := net.SplitHostPort(s)
		if err != nil {
			return nil, errors.New("use host:port:user:password, or a socks5://, http://, ssh:// or vless:// link")
		}
		host, portStr = h, p
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port <= 0 || port > 65535 {
		return nil, errBadPort
	}
	p := &Profile{Kind: KindSOCKS5, Host: host, Port: port, Username: user, Password: pass, Name: host}
	return p, p.validate()
}

func orDefault(v, d int) int {
	if v == 0 {
		return d
	}
	return v
}
