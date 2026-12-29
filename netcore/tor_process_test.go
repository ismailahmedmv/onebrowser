package onecore

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// The test binary stands in for tor: run with ONECORE_FAKE_TOR=1 it reads
// tor's arguments, writes the control port and cookie files, and answers the
// control commands the engine sends.
func TestMain(m *testing.M) {
	if os.Getenv("ONECORE_FAKE_TOR") == "1" {
		fakeTor()
		return
	}
	os.Exit(m.Run())
}

func fakeTor() {
	args := map[string][]string{}
	for i := 1; i+1 < len(os.Args); i++ {
		if strings.HasPrefix(os.Args[i], "--") || os.Args[i] == "-f" {
			args[os.Args[i]] = append(args[os.Args[i]], os.Args[i+1])
			i++
		}
	}
	// The test reads back what tor was given.
	b, _ := json.Marshal(args)
	os.WriteFile(args["--DataDirectory"][0]+"/args.json", b, 0o600)

	socks, _ := net.Listen("tcp", "127.0.0.1:0")
	ctl, _ := net.Listen("tcp", "127.0.0.1:0")
	// The port first, so a cookie left from an earlier run would be used.
	os.WriteFile(args["--ControlPortWriteToFile"][0], []byte("PORT="+ctl.Addr().String()+"\n"), 0o600)
	time.Sleep(150 * time.Millisecond)
	os.WriteFile(args["--CookieAuthFile"][0], []byte("0123456789abcdef0123456789abcdef"), 0o600)

	conn, err := ctl.Accept()
	if err != nil {
		os.Exit(1)
	}
	r := bufio.NewReader(conn)
	w := func(s string) { conn.Write([]byte(s + "\r\n")) }
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			os.Exit(0) // the owner closed the connection: tor exits
		}
		line = strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(line, "AUTHENTICATE "):
			if line == "AUTHENTICATE 3031323334353637383961626364656630313233343536373839616263646566" {
				w("250 OK")
			} else {
				w("515 Authentication failed")
			}
		case line == "GETINFO net/listeners/socks":
			if os.Getenv("ONECORE_FAKE_TOR_SLOW") == "1" {
				os.WriteFile(args["--DataDirectory"][0]+"/asked", nil, 0o600)
				time.Sleep(400 * time.Millisecond)
			}
			if socks == nil {
				w(`250-net/listeners/socks=`)
			} else {
				w(`250-net/listeners/socks="` + socks.Addr().String() + `"`)
			}
			w("250 OK")
		case line == "SETCONF DisableNetwork=1":
			// Like tor, close the port, and open another one when it's back.
			if socks != nil {
				socks.Close()
				socks = nil
			}
			w("250 OK")
		case line == "GETINFO status/bootstrap-phase":
			w(`250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=10 TAG=conn_done SUMMARY="Connected to a relay"`)
			w("250 OK")
		case line == "SETEVENTS STATUS_CLIENT":
			w("250 OK")
			w(`650 STATUS_CLIENT NOTICE BOOTSTRAP PROGRESS=100 TAG=done SUMMARY="Done"`)
		case strings.HasPrefix(line, "SETCONF ExitNodes=\"{zz}\""):
			w(`552 Unrecognized value`)
		case line == "SIGNAL SHUTDOWN":
			w("250 OK")
			os.Exit(0)
		default:
			// TAKEOWNERSHIP, SETCONF, SIGNAL NEWNYM
			if socks == nil && strings.Contains(line, `DisableNetwork="0"`) {
				socks, _ = net.Listen("tcp", "127.0.0.1:0")
			}
			w("250 OK")
		}
	}
}

func TestTorProcessStartsAndIsControlled(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("ONECORE_FAKE_TOR", "1")
	dir := t.TempDir()
	options := "ExitNodes {de}\nStrictNodes 1"
	if err := StartTor(exe, dir, "/geo", options); err != nil {
		t.Fatal(err)
	}
	defer StopTor()

	if TorSocksPort() == 0 {
		t.Fatal("no SOCKS port")
	}
	var given map[string][]string
	b, _ := os.ReadFile(dir + "/args.json")
	json.Unmarshal(b, &given)
	if got := given["--ExitNodes"]; len(got) != 1 || got[0] != "{de}" {
		t.Errorf("ExitNodes = %v", got)
	}
	if got := given["--GeoIPFile"]; len(got) != 1 || got[0] != "/geo/geoip" {
		t.Errorf("GeoIPFile = %v", got)
	}
	if len(given["--__OwningControllerProcess"]) != 1 {
		t.Error("tor isn't told the app's process")
	}

	deadline := time.Now().Add(3 * time.Second)
	for {
		var st struct {
			Running  bool
			Progress int
		}
		json.Unmarshal([]byte(TorStatusJSON()), &st)
		if st.Running && st.Progress == 100 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("status = %s", TorStatusJSON())
		}
		time.Sleep(20 * time.Millisecond)
	}

	if err := TorSetOptions("UseBridges 1\nBridge snowflake 1.2.3.4:443 FP url=https://x/"); err != nil {
		t.Fatal(err)
	}
	if err := TorSetOptions("ExitNodes {zz}"); err == nil {
		t.Error("tor's refusal wasn't reported")
	}
	if err := TorNewIdentity(); err != nil {
		t.Fatal(err)
	}
	if err := TorDisable(); err != nil {
		t.Fatal(err)
	}
	// Starting again applies the options to the running tor.
	if err := StartTor(exe, dir, "", ""); err != nil {
		t.Fatal(err)
	}

	StopTor()
	if TorSocksPort() != 0 || TorNewIdentity() == nil {
		t.Error("tor still looks running after StopTor")
	}
}

func TestTorStartFailsCleanly(t *testing.T) {
	err := StartTor("/nonexistent/tor", t.TempDir(), "", "")
	if err == nil {
		t.Fatal("expected an error")
	}
	if strings.Contains(TorStatusJSON(), `"running":true`) {
		t.Error("reported running")
	}
	if err := StartTor("/bin/true", t.TempDir(), "", "Bad\"Key x"); err == nil {
		t.Error("bad option accepted")
	}
	_ = exec.ErrNotFound
}

func TestParseBootstrapAndSetconf(t *testing.T) {
	p, s, ok := parseBootstrap(`650 STATUS_CLIENT NOTICE BOOTSTRAP PROGRESS=85 TAG=ap_conn SUMMARY="Connecting to a relay"`)
	if !ok || p != 85 || s != "Connecting to a relay" {
		t.Errorf("got %d %q %v", p, s, ok)
	}
	if _, _, ok := parseBootstrap("650 STATUS_CLIENT NOTICE CIRCUIT_ESTABLISHED"); ok {
		t.Error("not a bootstrap line")
	}
	got := setconfArgs([]torOption{{"Bridge", `a "b" c\d`}, {"UseBridges", "1"}})
	if got != `Bridge="a \"b\" c\\d" UseBridges="1"` {
		t.Errorf("setconf = %s", got)
	}
	if _, err := parseTorOptions("__OwningControllerProcess 1"); err == nil {
		t.Error("private option accepted")
	}
}

// Tor closes its SOCKS port while paused and opens another one afterwards.
func TestTorPortAfterPause(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("ONECORE_FAKE_TOR", "1")
	dir := t.TempDir()
	// A cookie from an earlier run, which this tor doesn't accept.
	os.WriteFile(dir+"/control_auth_cookie", []byte(strings.Repeat("x", 32)), 0o600)
	if err := StartTor(exe, dir, "", ""); err != nil {
		t.Fatal(err)
	}
	defer StopTor()
	first := TorSocksPort()
	if err := TorDisable(); err != nil {
		t.Fatal(err)
	}
	if p := TorSocksPort(); p != 0 {
		t.Fatalf("port %d while paused", p)
	}
	// Hold the old port, so tor can't get the same one by chance.
	if l, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", first)); err == nil {
		defer l.Close()
	}
	if err := StartTor(exe, dir, "", ""); err != nil {
		t.Fatal(err)
	}
	p := TorSocksPort()
	if p == 0 || p == first {
		t.Fatalf("port %d after resuming, %d before", p, first)
	}
	c, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", p))
	if err != nil {
		t.Fatal(err)
	}
	c.Close()
}

func TestTorWithoutSocksPort(t *testing.T) {
	for answer, want := range map[string]int{"": 0, `"unix:/x"`: 0, `"unix:/x" "127.0.0.1:9050"`: 9050} {
		a, b := net.Pipe()
		go func() {
			bufio.NewReader(b).ReadString('\n')
			b.Write([]byte("250-net/listeners/socks=" + answer + "\r\n250 OK\r\n"))
		}()
		p, err := newTorControl(a, nil, nil, nil).socksPort()
		if p != want || (err == nil) != (want != 0) {
			t.Errorf("%q: port %d, %v", answer, p, err)
		}
		a.Close()
		b.Close()
	}
}

// Clearing the old bridges and setting the new ones is one command, so Tor
// never connects without bridges in between.
func TestTorSettingsChangeInOneCommand(t *testing.T) {
	got := torSetCommand([]torOption{{"UseBridges", "1"}, {"Bridge", "a"}, {"Bridge", "b"}})
	want := `SETCONF UseBridges="1" Bridge="a" Bridge="b" DisableNetwork="0" ExitNodes StrictNodes ClientTransportPlugin`
	if got != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}
}

func TestStopTorWhileStarting(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("ONECORE_FAKE_TOR", "1")
	t.Setenv("ONECORE_FAKE_TOR_SLOW", "1")
	dir := t.TempDir()
	started := make(chan error, 1)
	go func() { started <- StartTor(exe, dir, "", "") }()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		if _, err := os.Stat(dir + "/asked"); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("tor wasn't started")
		}
	}
	StopTor()
	if err := <-started; err == nil {
		t.Error("StartTor reported success after StopTor")
	}
	if TorSocksPort() != 0 || strings.Contains(TorStatusJSON(), `"running":true`) {
		t.Errorf("still looks running: %s", TorStatusJSON())
	}
}

// Tor's list of relays is 2 MB in 40,000 lines. It mustn't hold up the
// commands that wait behind it, least of all on a phone.
func TestTorControlLongAnswer(t *testing.T) {
	client, server := net.Pipe()
	defer server.Close()
	c := newTorControl(client, nil, nil, nil)
	defer c.close()
	line := strings.Repeat("x", 46)
	const count = 40000
	go func() {
		bufio.NewReader(server).ReadString('\n')
		io.WriteString(server, "250+ns/all=\r\n"+strings.Repeat(line+"\r\n", count)+".\r\n250 OK\r\n")
	}()
	start := time.Now()
	got, err := c.command("GETINFO ns/all")
	if err != nil {
		t.Fatal(err)
	}
	if want := len("ns/all=") + count*(len(line)+1); len(got) != 2 || len(got[0]) != want {
		t.Fatalf("%d parts, the first %d bytes, want %d", len(got), len(got[0]), want)
	}
	if took := time.Since(start); took > 2*time.Second {
		t.Errorf("reading it took %v", took)
	}
}
