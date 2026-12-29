// Command onecore-host runs One Browser's network engine for the Windows app.
//
// The phone apps link the engine as a library (gomobile). On Windows the app
// starts this program instead and talks to it over its standard input and
// output, one JSON object per line, so the app needs no C toolchain and a
// crash here can't take the browser down with it.
//
// Request:  {"id":1,"method":"start","params":{...}}
// Answer:   {"id":1,"result":...} or {"id":1,"error":"..."}
// Log line: {"log":"..."}
//
// The program exits when its standard input closes, which happens when the
// app quits or crashes, so it never outlives the browser.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sync"

	onecore "github.com/ismailahmedmv/onebrowser/netcore"
)

func main() {
	h := newHost(os.Stdout)
	h.run(os.Stdin)
	h.close()
}

type request struct {
	ID     int64           `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params"`
}

type response struct {
	ID     int64  `json:"id"`
	Result any    `json:"result,omitempty"`
	Error  string `json:"error,omitempty"`
}

type host struct {
	outMu  sync.Mutex
	out    *json.Encoder
	engine *onecore.Engine
	fronts *fronts
}

func newHost(w io.Writer) *host {
	h := &host{out: json.NewEncoder(w), engine: onecore.NewEngine()}
	h.fronts = newFronts(h.engine)
	h.engine.SetLogger(logger{h})
	return h
}

type logger struct{ h *host }

func (l logger) Log(line string) { l.h.write(map[string]string{"log": line}) }

func (h *host) write(v any) {
	h.outMu.Lock()
	defer h.outMu.Unlock()
	h.out.Encode(v)
}

// run answers requests until r closes. Each request runs on its own
// goroutine, because tests and account imports can take many seconds.
func (h *host) run(r io.Reader) {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	var wg sync.WaitGroup
	for sc.Scan() {
		var req request
		if err := json.Unmarshal(sc.Bytes(), &req); err != nil {
			h.write(response{Error: "bad request: " + err.Error()})
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			result, err := h.call(req.Method, req.Params)
			resp := response{ID: req.ID, Result: result}
			if err != nil {
				resp.Error = err.Error()
				resp.Result = nil
			}
			h.write(resp)
		}()
	}
	wg.Wait()
}

func (h *host) close() {
	h.fronts.closeAll()
	h.engine.Stop()
	onecore.StopTor()
	onecore.StopBridgeTransports()
}

// rawJSON passes a JSON string from the engine through without quoting it.
type rawJSON string

func (r rawJSON) MarshalJSON() ([]byte, error) {
	if r == "" {
		return []byte("null"), nil
	}
	return []byte(r), nil
}

func jsonResult(s string, err error) (any, error) {
	if err != nil {
		return nil, err
	}
	return rawJSON(s), nil
}

func (h *host) call(method string, raw json.RawMessage) (any, error) {
	var p struct {
		Config         json.RawMessage `json:"config"`
		User           string          `json:"user"`
		Port           int             `json:"port"`
		ID             string          `json:"id"`
		TimeoutMs      int             `json:"timeoutMs"`
		Link           string          `json:"link"`
		APIKey         string          `json:"apiKey"`
		Username       string          `json:"username"`
		Password       string          `json:"password"`
		Country        string          `json:"country"`
		Limit          int             `json:"limit"`
		StateDir       string          `json:"stateDir"`
		Text           string          `json:"text"`
		ExitCountry    string          `json:"exitCountry"`
		Bridges        json.RawMessage `json:"bridges"`
		TransportPorts json.RawMessage `json:"transportPorts"`
		TorPath        string          `json:"torPath"`
		DataDir        string          `json:"dataDir"`
		GeoIPDir       string          `json:"geoipDir"`
		Realm          string          `json:"realm"`
		Exact          bool            `json:"exact"`
		Options        string          `json:"options"`
		Paused         bool            `json:"paused"`
	}
	if len(raw) > 0 && string(raw) != "null" {
		if err := json.Unmarshal(raw, &p); err != nil {
			return nil, fmt.Errorf("bad params: %w", err)
		}
	}
	switch method {
	case "version":
		return onecore.EngineVersion(), nil
	case "start":
		port, err := h.engine.Start(string(p.Config))
		if err != nil {
			return nil, err
		}
		h.fronts.setToken(tokenOf(p.Config))
		return map[string]int{"port": port}, nil
	case "update":
		if err := h.engine.Update(string(p.Config)); err != nil {
			return nil, err
		}
		h.fronts.setToken(tokenOf(p.Config))
		return true, nil
	case "listenAs":
		if p.Password != "" {
			h.fronts.setLock(p.Password, p.Realm)
		}
		port, err := h.fronts.listen(p.User, p.Port, p.Exact)
		if err != nil {
			return nil, err
		}
		return map[string]int{"port": port}, nil
	case "pause":
		// Stops every page's traffic (or lets it go again) without dropping the ports.
		h.fronts.setPaused(p.Paused)
		return true, nil
	case "stop":
		h.fronts.closeAll()
		h.engine.Stop()
		return true, nil
	case "testProfile":
		return rawJSON(h.engine.TestProfile(p.ID, p.TimeoutMs)), nil
	case "profileStatus":
		return rawJSON(h.engine.ProfileStatus(p.ID)), nil
	case "dnsPresets":
		return rawJSON(onecore.DNSPresetsJSON()), nil
	case "validateConfig":
		return onecore.ValidateConfig(string(p.Config)), nil
	case "parseLink":
		return jsonResult(onecore.ParseLink(p.Link))
	case "webshare":
		return jsonResult(onecore.WebshareProxies(p.APIKey))
	case "nordSocks":
		return jsonResult(onecore.NordVPNSocksServers(p.Username, p.Password))
	case "nordHttps":
		return jsonResult(onecore.NordVPNHTTPSServers(p.Username, p.Password, p.Country, p.Limit))
	case "pia":
		return jsonResult(onecore.PIASocksServers(p.Username, p.Password))
	case "startBridgeTransports":
		return jsonResult(onecore.StartBridgeTransports(p.StateDir))
	case "builtinBridges":
		return jsonResult(onecore.BuiltinBridges())
	case "recommendedBridges":
		return jsonResult(onecore.RecommendedBridges(p.Country))
	case "parseBridgeLines":
		return jsonResult(onecore.ParseBridgeLines(p.Text))
	case "torrcOptions":
		return onecore.TorrcOptions(p.ExitCountry, string(p.Bridges), string(p.TransportPorts))
	case "startTor":
		// Starts tor.exe, or applies new options when it already runs.
		if err := onecore.StartTor(p.TorPath, p.DataDir, p.GeoIPDir, p.Options); err != nil {
			return nil, err
		}
		h.engine.CloseProfileConnections(onecore.KindTor)
		return map[string]int{"socksPort": onecore.TorSocksPort()}, nil
	case "torSocksPort":
		return onecore.TorSocksPort(), nil
	case "torStatus":
		return rawJSON(onecore.TorStatusJSON()), nil
	case "torCountries":
		list, err := onecore.TorExitCountriesJSON()
		return rawJSON(list), err
	case "torDisable":
		return true, onecore.TorDisable()
	case "torNewIdentity":
		if err := onecore.TorNewIdentity(); err != nil {
			return nil, err
		}
		h.engine.CloseProfileConnections(onecore.KindTor)
		return true, nil
	case "stopTor":
		onecore.StopTor()
		return true, nil
	default:
		return nil, fmt.Errorf("unknown method %q", method)
	}
}

func tokenOf(config json.RawMessage) string {
	var c struct {
		Token string `json:"token"`
	}
	json.Unmarshal(config, &c)
	return c.Token
}
