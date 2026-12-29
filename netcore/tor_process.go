package onecore

import (
	"bufio"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Tor on Mac and Windows. Those apps ship the Tor Project's own prebuilt tor
// program (the Tor Expert Bundle) inside the app, and the engine runs it:
// starts it, talks to it on its control port, and stops it. iPhone and iPad
// can't run helper programs, so they keep Tor.framework; Android keeps
// tor-android.
//
// The settings are the same "Key Value" lines TorrcOptions makes, so exit
// country and bridges work the same everywhere. Tor exits by itself when the
// app does: the engine takes ownership of it on the control connection, and
// __OwningControllerProcess names the app's process as a fallback.
//
// Order of use: StartTor, then TorSocksPort for the SOCKS port; TorSetOptions
// when settings change; TorDisable to pause; StopTor when the app closes.

// torStartTimeout is how long tor may take to open its control port.
var torStartTimeout = 30 * time.Second

type torProcess struct {
	mu        sync.Mutex
	cmd       *exec.Cmd
	exited    chan struct{}
	ctrl      *torControl
	socksPort int
	progress  int
	summary   string
	lastErr   string
}

var (
	tor        = &torProcess{}
	torStartMu sync.Mutex
	torSetMu   sync.Mutex // one SETCONF at a time, with the port it leads to
)

// StartTor starts the tor program at torPath (tor, or tor.exe on Windows).
// dataDir is a folder the app owns, for tor's state and cache. geoipDir holds
// the geoip and geoip6 files for exit countries ("" if there are none).
// optionsText is TorrcOptions' output. If Tor is already running, the new
// options are applied instead.
func StartTor(torPath, dataDir, geoipDir, optionsText string) error {
	// One start at a time, so two quick calls can't start two tors.
	torStartMu.Lock()
	defer torStartMu.Unlock()
	tor.mu.Lock()
	running := tor.ctrl != nil
	tor.mu.Unlock()
	if running {
		return TorSetOptions(optionsText)
	}
	return tor.start(torPath, dataDir, geoipDir, optionsText)
}

// TorSocksPort is the SOCKS port tor listens on (127.0.0.1), or 0. It is 0
// while Tor is paused, and usually another one after that.
func TorSocksPort() int {
	tor.mu.Lock()
	defer tor.mu.Unlock()
	return tor.socksPort
}

// TorStatusJSON reports how far Tor has got, e.g.
// {"running":true,"progress":85,"summary":"Loading relay descriptors","error":""}.
// progress 100 means Tor is ready.
func TorStatusJSON() string {
	tor.mu.Lock()
	defer tor.mu.Unlock()
	b, _ := json.Marshal(map[string]any{
		"running":  tor.ctrl != nil,
		"progress": tor.progress,
		"summary":  tor.summary,
		"error":    tor.lastErr,
	})
	return string(b)
}

// TorSetOptions applies new settings while Tor runs, and turns its network
// back on. Settings the last call set that this one doesn't are undone.
func TorSetOptions(optionsText string) error {
	ctrl, err := tor.control()
	if err != nil {
		return err
	}
	opts, err := parseTorOptions(optionsText)
	if err != nil {
		return err
	}
	return tor.set(ctrl, torSetCommand(opts), true)
}

// set changes tor's settings and reads its SOCKS port again: tor closes the
// port while its network is off and opens another one afterwards.
func (t *torProcess) set(ctrl *torControl, cmd string, network bool) error {
	torSetMu.Lock()
	defer torSetMu.Unlock()
	if _, err := ctrl.command(cmd); err != nil {
		return err
	}
	port := 0
	var err error
	if network {
		port, err = ctrl.socksPort()
	}
	t.mu.Lock()
	if t.ctrl == ctrl {
		t.socksPort = port
	}
	t.mu.Unlock()
	return err
}

// torSetCommand sets opts and clears the settings they leave out (a key with
// no value), so a removed exit country or bridge goes away. It is one command
// because Tor applies all of it or none: clearing first would let Tor connect
// without its bridges for a moment, or for good if the new ones were refused.
func torSetCommand(opts []torOption) string {
	given := map[string]bool{}
	for _, o := range opts {
		given[o.key] = true
	}
	opts = append(opts[:len(opts):len(opts)], torOption{"DisableNetwork", "0"})
	cmd := "SETCONF " + setconfArgs(opts)
	for _, key := range []string{"ExitNodes", "StrictNodes", "UseBridges", "Bridge", "ClientTransportPlugin"} {
		if !given[key] {
			cmd += " " + key
		}
	}
	return cmd
}

// TorDisable pauses Tor (no network) without stopping it, so turning it on
// again is quick.
func TorDisable() error {
	ctrl, err := tor.control()
	if err != nil {
		return err
	}
	return tor.set(ctrl, "SETCONF DisableNetwork=1", false)
}

// TorNewIdentity asks Tor for new circuits, so Tor tabs get a new address.
func TorNewIdentity() error {
	ctrl, err := tor.control()
	if err != nil {
		return err
	}
	_, err = ctrl.command("SIGNAL NEWNYM")
	return err
}

// StopTor stops tor and waits briefly for it to exit.
func StopTor() { tor.stop() }

func (t *torProcess) control() (*torControl, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.ctrl == nil {
		return nil, errors.New("Tor isn't running")
	}
	return t.ctrl, nil
}

func (t *torProcess) start(torPath, dataDir, geoipDir, optionsText string) error {
	opts, err := parseTorOptions(optionsText)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	portFile := filepath.Join(dataDir, "control.port")
	cookieFile := filepath.Join(dataDir, "control_auth_cookie")
	// Last run's files would send us to the wrong port with the wrong cookie.
	os.Remove(portFile)
	os.Remove(cookieFile)
	// An empty torrc, so a tor installed elsewhere can't add its own settings.
	torrc := filepath.Join(dataDir, "torrc")
	if err := os.WriteFile(torrc, nil, 0o600); err != nil {
		return err
	}

	args := []string{
		"-f", torrc, "--defaults-torrc", torrc,
		"--DataDirectory", dataDir,
		"--SocksPort", "127.0.0.1:auto",
		"--ControlPort", "127.0.0.1:auto",
		"--ControlPortWriteToFile", portFile,
		"--CookieAuthentication", "1",
		"--CookieAuthFile", cookieFile,
		"--ClientOnly", "1",
		"--AvoidDiskWrites", "1",
		"--ClientUseIPv6", "1",
		"--__OwningControllerProcess", strconv.Itoa(os.Getpid()),
		"--Log", "notice stdout",
	}
	if geoipDir != "" {
		args = append(args,
			"--GeoIPFile", filepath.Join(geoipDir, "geoip"),
			"--GeoIPv6File", filepath.Join(geoipDir, "geoip6"))
	}
	for _, o := range opts {
		args = append(args, "--"+o.key, o.value)
	}

	cmd := exec.Command(torPath, args...)
	cmd.Dir = dataDir
	hideWindow(cmd)
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("couldn't start Tor: %w", err)
	}
	exited := make(chan struct{})
	go func() { cmd.Wait(); close(exited) }()

	t.mu.Lock()
	t.cmd, t.exited = cmd, exited
	t.progress, t.summary, t.lastErr = 0, "Starting", ""
	t.mu.Unlock()

	ctrl, err := connectTorControl(portFile, cookieFile, exited, t.setBootstrap)
	if err != nil {
		cmd.Process.Kill()
		t.setError(err)
		return err
	}
	// Tor exits when this connection closes, so it never outlives the app.
	if _, err := ctrl.command("TAKEOWNERSHIP"); err != nil {
		ctrl.close()
		cmd.Process.Kill()
		t.setError(err)
		return err
	}
	port, err := ctrl.socksPort()
	if err != nil {
		ctrl.close()
		cmd.Process.Kill()
		t.setError(err)
		return err
	}
	// Where Tor is now, then every change after.
	if lines, err := ctrl.command("GETINFO status/bootstrap-phase"); err == nil {
		for _, l := range lines {
			if p, s, ok := parseBootstrap(l); ok {
				t.setBootstrap(p, s)
			}
		}
	}
	if _, err := ctrl.command("SETEVENTS STATUS_CLIENT"); err != nil {
		ctrl.close()
		cmd.Process.Kill()
		t.setError(err)
		return err
	}

	t.mu.Lock()
	if t.cmd != cmd {
		// StopTor ran meanwhile, or tor already exited.
		t.mu.Unlock()
		ctrl.close()
		cmd.Process.Kill()
		return errors.New("Tor was stopped while starting")
	}
	t.ctrl, t.socksPort = ctrl, port
	t.mu.Unlock()
	SetTorControl(ctrl.address, ctrl.cookie)

	go func() {
		<-exited
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.cmd == cmd {
			if t.ctrl != nil {
				t.lastErr = "Tor stopped unexpectedly."
				SetTorControl("", "")
			}
			t.ctrl, t.cmd, t.socksPort = nil, nil, 0
		}
	}()
	return nil
}

func (t *torProcess) stop() {
	t.mu.Lock()
	ctrl, cmd, exited := t.ctrl, t.cmd, t.exited
	t.ctrl, t.cmd, t.socksPort, t.progress, t.summary = nil, nil, 0, 0, ""
	t.mu.Unlock()
	if ctrl != nil {
		SetTorControl("", "")
		ctrl.command("SIGNAL SHUTDOWN")
		ctrl.close()
	}
	if cmd != nil {
		select {
		case <-exited:
		case <-time.After(3 * time.Second):
			cmd.Process.Kill()
		}
	}
}

func (t *torProcess) setBootstrap(progress int, summary string) {
	t.mu.Lock()
	t.progress, t.summary = progress, summary
	t.mu.Unlock()
}

func (t *torProcess) setError(err error) {
	t.mu.Lock()
	t.lastErr = err.Error()
	t.cmd = nil
	t.mu.Unlock()
}

// MARK: - Options

type torOption struct{ key, value string }

// parseTorOptions reads TorrcOptions' "Key Value" lines.
func parseTorOptions(text string) ([]torOption, error) {
	var out []torOption
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		key, value, ok := strings.Cut(line, " ")
		if !ok || key == "" || strings.ContainsAny(key, "\"=") || strings.HasPrefix(key, "__") {
			return nil, fmt.Errorf("bad Tor setting %q", line)
		}
		out = append(out, torOption{key, strings.TrimSpace(value)})
	}
	return out, nil
}

// setconfArgs quotes values for the control port: Key="value" ...
func setconfArgs(opts []torOption) string {
	parts := make([]string, len(opts))
	for i, o := range opts {
		v := strings.ReplaceAll(o.value, `\`, `\\`)
		v = strings.ReplaceAll(v, `"`, `\"`)
		parts[i] = o.key + `="` + v + `"`
	}
	return strings.Join(parts, " ")
}

// MARK: - Control port

// torControl is a minimal client for Tor's control protocol: one command at
// a time, with bootstrap events (650 lines) read alongside.
type torControl struct {
	conn        net.Conn
	cmdMu       sync.Mutex
	replies     chan []string
	readErr     chan error
	onBootstrap func(progress int, summary string)
	onEvent     func(line string) // every event, without its code
	onEnd       func()            // the connection ended
	then        atomic.Pointer[func(string)]
	// How it was reached, for a connection beside this one.
	address, cookie string
}

func connectTorControl(portFile, cookieFile string, exited <-chan struct{}, onBootstrap func(int, string)) (*torControl, error) {
	deadline := time.Now().Add(torStartTimeout)
	var addr string
	var cookie []byte
	for {
		if b, err := os.ReadFile(portFile); err == nil {
			// "PORT=127.0.0.1:43567"
			for _, line := range strings.Split(string(b), "\n") {
				if a, ok := strings.CutPrefix(strings.TrimSpace(line), "PORT="); ok {
					addr = a
				}
			}
		}
		// Tor may write the port before the cookie, which is 32 bytes.
		if cookie, _ = os.ReadFile(cookieFile); addr != "" && len(cookie) == 32 {
			break
		}
		select {
		case <-exited:
			return nil, errors.New("Tor stopped while starting")
		case <-time.After(100 * time.Millisecond):
		}
		if time.Now().After(deadline) {
			return nil, errors.New("Tor didn't start in time")
		}
	}
	conn, err := net.DialTimeout("tcp", addr, 5*time.Second)
	if err != nil {
		return nil, fmt.Errorf("couldn't reach Tor: %w", err)
	}
	c := newTorControl(conn, onBootstrap, nil, nil)
	c.address, c.cookie = addr, hex.EncodeToString(cookie)
	if _, err := c.command("AUTHENTICATE " + hex.EncodeToString(cookie)); err != nil {
		c.close()
		return nil, fmt.Errorf("couldn't sign in to Tor: %w", err)
	}
	return c, nil
}

func newTorControl(conn net.Conn, onBootstrap func(int, string), onEvent func(string), onEnd func()) *torControl {
	c := &torControl{conn: conn, replies: make(chan []string), readErr: make(chan error, 1), onBootstrap: onBootstrap, onEvent: onEvent, onEnd: onEnd}
	go c.read()
	return c
}

func (c *torControl) close() { c.conn.Close() }

// read splits what Tor sends into replies to commands and async events.
func (c *torControl) read() {
	if c.onEnd != nil {
		defer c.onEnd()
	}
	r := bufio.NewReaderSize(c.conn, 64<<10)
	var reply []string
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			c.readErr <- err
			close(c.replies)
			return
		}
		line = strings.TrimRight(line, "\r\n")
		if len(line) < 4 {
			continue
		}
		if line[3] == '+' {
			// A data block, ending with a line holding only ".". The list
			// of relays has tens of thousands of lines.
			var block strings.Builder
			block.WriteString(line)
			for {
				more, err := r.ReadString('\n')
				if err != nil {
					c.readErr <- err
					close(c.replies)
					return
				}
				more = strings.TrimRight(more, "\r\n")
				if more == "." {
					break
				}
				block.WriteString("\n")
				block.WriteString(more)
			}
			line = block.String()
		}
		if strings.HasPrefix(line, "650") {
			if line[3] == ' ' && c.onBootstrap != nil {
				if p, s, ok := parseBootstrap(line); ok {
					c.onBootstrap(p, s)
				}
			}
			if c.onEvent != nil {
				c.onEvent(line[4:])
			}
			continue
		}
		reply = append(reply, line)
		if line[3] == ' ' {
			if then := c.then.Swap(nil); then != nil && strings.HasPrefix(line, "250") {
				(*then)(line[4:])
			}
			c.replies <- reply
			reply = nil
		}
	}
}

// command sends one command and returns its reply lines without the codes.
func (c *torControl) command(cmd string) ([]string, error) { return c.commandThen(cmd, nil) }

// commandThen also gives the last line of a good answer to then, before
// anything Tor sends after it is read.
func (c *torControl) commandThen(cmd string, then func(last string)) ([]string, error) {
	c.cmdMu.Lock()
	defer c.cmdMu.Unlock()
	if then != nil {
		c.then.Store(&then)
	}
	c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if _, err := c.conn.Write([]byte(cmd + "\r\n")); err != nil {
		return nil, err
	}
	select {
	case reply, ok := <-c.replies:
		if !ok {
			return nil, errors.New("Tor closed the control connection")
		}
		last := reply[len(reply)-1]
		if !strings.HasPrefix(last, "250") {
			return nil, fmt.Errorf("Tor: %s", strings.TrimSpace(last[3:]))
		}
		out := make([]string, len(reply))
		for i, l := range reply {
			out[i] = l[4:]
		}
		return out, nil
	case <-time.After(15 * time.Second):
		// A late answer would be taken as the next command's, so give up on
		// this connection.
		c.conn.Close()
		return nil, errors.New("Tor didn't answer")
	}
}

// socksPort asks Tor which port it chose for SOCKS.
func (c *torControl) socksPort() (int, error) {
	lines, err := c.command("GETINFO net/listeners/socks")
	if err != nil {
		return 0, err
	}
	for _, l := range lines {
		v, ok := strings.CutPrefix(l, "net/listeners/socks=")
		if !ok {
			continue
		}
		// "127.0.0.1:43567", quoted, maybe several separated by spaces.
		// It's empty while Tor's network is off.
		for _, addr := range strings.Fields(v) {
			if _, p, err := net.SplitHostPort(strings.Trim(addr, `"`)); err == nil {
				if n, err := strconv.Atoi(p); err == nil && n > 0 {
					return n, nil
				}
			}
		}
	}
	return 0, errors.New("Tor has no SOCKS port")
}

// parseBootstrap reads PROGRESS and SUMMARY from a bootstrap status line,
// an event ("650 STATUS_CLIENT NOTICE BOOTSTRAP PROGRESS=85 TAG=... SUMMARY=\"...\"")
// or a GETINFO status/bootstrap-phase answer.
func parseBootstrap(line string) (int, string, bool) {
	if !strings.Contains(line, "BOOTSTRAP") {
		return 0, "", false
	}
	i := strings.Index(line, "PROGRESS=")
	if i < 0 {
		return 0, "", false
	}
	rest := line[i+len("PROGRESS="):]
	end := strings.IndexAny(rest, " \"")
	if end < 0 {
		end = len(rest)
	}
	progress, err := strconv.Atoi(rest[:end])
	if err != nil {
		return 0, "", false
	}
	summary := ""
	if j := strings.Index(line, `SUMMARY="`); j >= 0 {
		s := line[j+len(`SUMMARY="`):]
		if k := strings.Index(s, `"`); k >= 0 {
			summary = s[:k]
		}
	}
	return progress, summary, true
}
