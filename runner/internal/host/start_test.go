package host_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"iter"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	dockerspec "github.com/moby/docker-image-spec/specs-go/v1"
	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/api/types/image"
	"github.com/moby/moby/api/types/jsonstream"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/host"
	"github.com/aixlehq/aixle-runner/internal/protocol"
	"github.com/aixlehq/aixle-runner/internal/tunnel"
)

// startDaemon is the fake daemon with what `host.start` adds: the pull, the image,
// and containers that are created, started, waited for and read. The kit's one-shot
// places a kit and prints the MITM variables; the support container prints the
// ready line and, as its mitmdump does, writes the CA certificate into the mounted
// directory.
type startDaemon struct {
	*fakeDaemon
	caDir  string
	kitDir string
	home   string

	mu       sync.Mutex
	calls    []string
	created  map[string]client.ContainerCreateOptions
	logs     map[string]string
	exitCode map[string]int64

	kitExit      int64
	supportExits bool
	noCA         bool
	onStart      func(name string)
	// cutCreate names a container whose create is made by the daemon and then
	// answered with the op's cancellation, as a cut connection does.
	cutCreate string
	cancel    context.CancelFunc
}

func newStartDaemon(d *fakeDaemon, caDir, kitDir string) *startDaemon {
	return &startDaemon{fakeDaemon: d, caDir: caDir, kitDir: kitDir,
		created: map[string]client.ContainerCreateOptions{}, logs: map[string]string{}, exitCode: map[string]int64{}}
}

func (s *startDaemon) record(call string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.calls = append(s.calls, call)
}

func (s *startDaemon) callList() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.calls)
}

func (s *startDaemon) Info(context.Context, client.InfoOptions) (client.SystemInfoResult, error) {
	return client.SystemInfoResult{}, nil
}

type pulled struct{ io.Reader }

func (pulled) Close() error { return nil }
func (pulled) JSONMessages(context.Context) iter.Seq2[jsonstream.Message, error] {
	return func(func(jsonstream.Message, error) bool) {}
}
func (pulled) Wait(context.Context) error { return nil }

func (s *startDaemon) ImagePull(_ context.Context, ref string, _ client.ImagePullOptions) (client.ImagePullResponse, error) {
	s.record("pull " + ref)
	return pulled{strings.NewReader("")}, nil
}

func (s *startDaemon) ImageInspect(context.Context, string, ...client.ImageInspectOption) (client.ImageInspectResult, error) {
	config := &dockerspec.DockerOCIImageConfig{}
	config.Env = []string{"PATH=/image/bin", "HOME=/home/claude", "COPILOT_AUTO_UPDATE=false", "SESSION_ID=image"}
	return client.ImageInspectResult{InspectResponse: image.InspectResponse{ID: "sha256:0123456789abcdef0123", Os: "linux", Architecture: "amd64", Config: config}}, nil
}

func (s *startDaemon) ContainerCreate(_ context.Context, o client.ContainerCreateOptions) (client.ContainerCreateResult, error) {
	s.record("create " + o.Name)
	s.mu.Lock()
	s.created[o.Name] = o
	s.mu.Unlock()
	s.add(fakeContainer{ID: o.Name, Name: o.Name, Labels: o.Config.Labels, State: container.State{Status: container.StateCreated}})
	if s.cutCreate == o.Name {
		s.cancel()
		return client.ContainerCreateResult{}, context.Canceled
	}
	return client.ContainerCreateResult{ID: o.Name}, nil
}

func (s *startDaemon) ContainerStart(_ context.Context, id string, _ client.ContainerStartOptions) (client.ContainerStartResult, error) {
	s.record("start " + id)
	if s.onStart != nil {
		s.onStart(id)
	}
	s.mu.Lock()
	o := s.created[id]
	s.mu.Unlock()
	switch o.Config.Labels[docker.LabelRole] {
	case host.RoleKit:
		if s.kitExit == 0 {
			if err := os.MkdirAll(filepath.Join(s.kitDir, "0123456789ab"), 0o755); err != nil {
				return client.ContainerStartResult{}, err
			}
			if err := os.WriteFile(filepath.Join(s.kitDir, "0123456789ab", "kit.path"), []byte("/home/claude/.local/bin\n"), 0o644); err != nil {
				return client.ContainerStartResult{}, err
			}
			if err := os.WriteFile(filepath.Join(s.kitDir, "0123456789ab", "kit.copied"), []byte(s.home+"/.cache/copilot\n/usr/local/bin/codex\n"), 0o644); err != nil {
				return client.ContainerStartResult{}, err
			}
		}
		s.mu.Lock()
		s.logs[id] = "env NODE_EXTRA_CA_CERTS=/home/claude/.mitmproxy/mitmproxy-ca-cert.pem\nenv HTTP_PROXY=http://127.0.0.1:1\ncli_version 2.0.0 (Claude Code)\n"
		s.exitCode[id] = s.kitExit
		s.mu.Unlock()
		s.setState(id, container.State{Status: container.StateExited, ExitCode: int(s.kitExit)})
	case host.RoleSupport:
		if s.supportExits {
			s.mu.Lock()
			s.logs[id] = "⚠  something broke\n"
			s.mu.Unlock()
			s.setState(id, container.State{Status: container.StateExited, ExitCode: 3})
			break
		}
		if !s.noCA {
			if err := os.WriteFile(filepath.Join(s.caDir, host.CACertificate), []byte("-----BEGIN CERTIFICATE-----\nCA\n-----END CERTIFICATE-----\n"), 0o644); err != nil {
				return client.ContainerStartResult{}, err
			}
		}
		s.mu.Lock()
		s.logs[id] = "✅ MITM proxy started\nContainer ready.\n"
		s.mu.Unlock()
		s.setState(id, container.State{Running: true, Status: container.StateRunning})
	}
	return client.ContainerStartResult{}, nil
}

func (s *startDaemon) ContainerWait(_ context.Context, id string, _ client.ContainerWaitOptions) client.ContainerWaitResult {
	s.record("wait " + id)
	s.mu.Lock()
	code := s.exitCode[id]
	s.mu.Unlock()
	result := make(chan container.WaitResponse, 1)
	result <- container.WaitResponse{StatusCode: code}
	return client.ContainerWaitResult{Result: result, Error: make(chan error)}
}

type logStream struct{ io.Reader }

func (logStream) Close() error { return nil }

func (s *startDaemon) ContainerLogs(_ context.Context, id string, _ client.ContainerLogsOptions) (client.ContainerLogsResult, error) {
	s.mu.Lock()
	out := s.logs[id]
	s.mu.Unlock()
	var buf bytes.Buffer
	if out != "" {
		w := &frameWriter{stream: 1, w: &buf}
		_, _ = w.Write([]byte(out))
	}
	return logStream{&buf}, nil
}

func (s *startDaemon) ContainerRemove(ctx context.Context, id string, o client.ContainerRemoveOptions) (client.ContainerRemoveResult, error) {
	s.record("remove " + id)
	return s.fakeDaemon.ContainerRemove(ctx, id, o)
}

// fakeProxy is the runner's callback-proxy relay.
type fakeProxy struct {
	docker.ProxyHost
	mu     sync.Mutex
	opened []string
	closed []int64
	busy   bool
}

func (p *fakeProxy) OpenListener(sessionID int64, port int) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.busy {
		return fmt.Errorf("bind: %w", syscall.EADDRINUSE)
	}
	p.opened = append(p.opened, strconv.FormatInt(sessionID, 10)+"@"+strconv.Itoa(port))
	return nil
}

func (p *fakeProxy) Close(sessionID int64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed = append(p.closed, sessionID)
}

func (p *fakeProxy) CloseAll() {}

type pipeDialer struct{}

func (pipeDialer) Dial(context.Context, int) (net.Conn, error) {
	a, b := net.Pipe()
	b.Close()
	return a, nil
}

// closedPortDialer answers every port but one: the one that is closed.
type closedPortDialer struct{ closed int }

func (d closedPortDialer) Dial(ctx context.Context, port int) (net.Conn, error) {
	if port == d.closed {
		return nil, syscall.ECONNREFUSED
	}
	return pipeDialer{}.Dial(ctx, port)
}

type startFixture struct {
	*fixture
	daemon   *startDaemon
	proxy    *fakeProxy
	serving  *tunnel.Serving
	home     string
	kitRoot  string
	sudoers  string
	tmuxSent [][]string
	runs     []string
	sudo     bool
	mu       sync.Mutex
}

func newStartFixture(t *testing.T) *startFixture {
	t.Helper()
	f := &startFixture{fixture: newFixture(t), proxy: &fakeProxy{}, serving: &tunnel.Serving{}, sudo: true}
	f.fixture.daemon.drop("c1")
	f.home = f.path("home", "claude")
	f.kitRoot = f.path("kits")
	f.sudoers = f.path("sudoers.d", "90-aixle-agent")
	for _, dir := range []string{f.backend.Paths.Workspace, f.kitRoot, filepath.Dir(f.sudoers)} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	bundle := f.path("system-bundle.pem")
	f.write(bundle, "SYSTEM ROOTS\n")
	caDir := filepath.Join(host.SessionDir(f.state, "k"), "mitm")
	f.daemon = newStartDaemon(f.fixture.daemon, caDir, f.kitRoot)
	f.daemon.home = f.home
	b := f.backend
	b.API = f.daemon
	b.Proxy = f.proxy
	b.Tunnel = f.serving
	b.Dialer = pipeDialer{}
	b.KitRoot = f.kitRoot
	b.SudoersFile = f.sudoers
	b.MitmLog = f.path("http.log")
	b.SystemBundles = []string{f.path("missing.pem"), bundle}
	b.ReadyTimeout = 2 * time.Second
	b.PollInterval = 5 * time.Millisecond
	b.ExecIn = func(context.Context, string, ...string) (int, string, error) { return 0, "", nil }
	b.LookPath = func(name string) (string, error) {
		if name == "sudo" && f.sudo {
			return "/usr/bin/sudo", nil
		}
		return "", errors.New("not found")
	}
	b.Run = func(_ context.Context, name string, args ...string) ([]byte, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.runs = append(f.runs, name+" "+strings.Join(args, " "))
		return nil, nil
	}
	b.Tmux = func(_ context.Context, id string, args ...string) (string, int, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.tmuxSent = append(f.tmuxSent, append([]string{id}, args...))
		return "0 \n", 0, nil
	}
	return f
}

func freePorts(t *testing.T, n int) []int {
	t.Helper()
	var ports []int
	var listeners []net.Listener
	for range n {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		listeners = append(listeners, l)
		ports = append(ports, l.Addr().(*net.TCPAddr).Port)
	}
	for _, l := range listeners {
		l.Close()
	}
	return ports
}

func (f *startFixture) payload() map[string]any {
	ports := freePorts(f.t, 7)
	return map[string]any{
		"image":       "ghcr.io/aixlehq/flow-claude-code:1",
		"cli_version": "2.0.0",
		"env":         map[string]string{"SESSION_ID": "7", "API_TOKEN": "s3cr3t-value", "TTYD_CMD": "claude --resume"},
		"home":        f.home,
		"mitm_port":   ports[5],
		"proxy_port":  ports[6],
		"tunnel": map[string]any{"ports": map[string]int{
			"tty": ports[0], "view": ports[1], "fs": ports[2], "upload": ports[3], "ide": ports[4],
		}},
		"agent_sudo": false,
	}
}

func (f *startFixture) start(payload map[string]any) protocol.Result {
	f.t.Helper()
	return f.op("host.start", payload)
}

func envFile(t *testing.T, state string) map[string]string {
	t.Helper()
	vars, err := host.ReadEnvFile(host.EnvFile(state, "k"))
	if err != nil {
		t.Fatal(err)
	}
	return vars
}

func TestHostStartRunsTheStepsInOrder(t *testing.T) {
	f := newStartFixture(t)
	r := f.start(f.payload())
	if r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	want := []string{
		"pull ghcr.io/aixlehq/flow-claude-code:1",
		"create aixle-k-7-kit", "start aixle-k-7-kit", "wait aixle-k-7-kit", "remove aixle-k-7-kit",
		"create aixle-k-7-support", "start aixle-k-7-support",
	}
	if got := f.daemon.callList(); !slices.Equal(got, want) {
		t.Fatalf("calls\n got %q\nwant %q", got, want)
	}
	if r.Data["name"] != "aixle-k-7-support" || r.Data["kit"] != filepath.Join(f.kitRoot, "0123456789ab") {
		t.Errorf("data %+v", r.Data)
	}
	// The CLI's command goes to the pane last, after the trust stores.
	if len(f.tmuxSent) != 1 || !slices.Equal(f.tmuxSent[0], []string{"aixle-k-7-support", "send-keys", "-t", "agent", "claude --resume", "Enter"}) {
		t.Errorf("tmux %q", f.tmuxSent)
	}
	if !f.exists(filepath.Join(f.home, ".mitmproxy", host.CACertificate)) {
		t.Error("the CA is not in the agent's home")
	}
	combined, _ := os.ReadFile(filepath.Join(f.home, ".mitmproxy", host.CombinedBundle))
	if !strings.HasPrefix(string(combined), "SYSTEM ROOTS\n") || !strings.Contains(string(combined), "BEGIN CERTIFICATE") {
		t.Errorf("combined bundle %q", combined)
	}
	if len(f.proxy.opened) != 1 || !strings.HasPrefix(f.proxy.opened[0], "7@") {
		t.Errorf("proxy listener %q", f.proxy.opened)
	}
	if _, ok := f.serving.Authorize(7, f.payload()["mitm_port"].(int)); ok {
		t.Error("the tunnel serves a port that is not one of the session's five")
	}
}

func TestHostStartTheSupportContainer(t *testing.T) {
	f := newStartFixture(t)
	p := f.payload()
	if r := f.start(p); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	o := f.daemon.created["aixle-k-7-support"]
	c, h := o.Config, o.HostConfig
	if c.User != "0" || h.NetworkMode != "host" || h.PidMode != "host" || h.Privileged {
		t.Errorf("user %q network %q pid %q privileged %v", c.User, h.NetworkMode, h.PidMode, h.Privileged)
	}
	if !slices.Equal(h.CapAdd, []string{"SYS_ADMIN", "SYS_PTRACE"}) || len(h.CapDrop) != 0 || len(h.SecurityOpt) != 0 {
		t.Errorf("capabilities add %q drop %q security %q", h.CapAdd, h.CapDrop, h.SecurityOpt)
	}
	caDir := filepath.Join(host.SessionDir(f.state, "k"), "mitm")
	for _, bind := range []string{"/:/host", caDir + ":/root/.mitmproxy", "/var/log/mitm:/var/log/mitm", "/workspace:/workspace"} {
		if !slices.Contains(h.Binds, bind) {
			t.Errorf("no bind %s in %q", bind, h.Binds)
		}
	}
	if !slices.Equal(c.Entrypoint, []string{"/usr/bin/tini", "--", host.SupportScript}) {
		t.Errorf("entrypoint %q", c.Entrypoint)
	}
	if c.Labels[docker.LabelRole] != host.RoleSupport || c.Labels[docker.LabelSession] != "7" || c.Labels[docker.LabelEnvironment] != "k" {
		t.Errorf("labels %v", c.Labels)
	}
	if c.Labels[docker.LabelProxyPort] != strconv.Itoa(p["proxy_port"].(int)) {
		t.Errorf("proxy-port label %q", c.Labels[docker.LabelProxyPort])
	}
	env := strings.Join(c.Env, "\n") + "\n"
	ports := p["tunnel"].(map[string]any)["ports"].(map[string]int)
	for _, line := range []string{
		"AIXLE_BIND_HOST=127.0.0.1", "AIXLE_HOST_SUPPORT=true", "AIXLE_HOST_ROOT=/host",
		"AIXLE_PANE_SHELL=" + host.PaneShell, "AIXLE_ENV_FILE=" + host.EnvFile(f.state, "k"),
		"MITMPROXY_DIR=/root/.mitmproxy", "MITM_PROXY_PORT=" + strconv.Itoa(p["mitm_port"].(int)),
		"TTYD_PORT=" + strconv.Itoa(ports["tty"]), "VIEW_PORT=" + strconv.Itoa(ports["view"]),
		"WATCHER_PORT=" + strconv.Itoa(ports["fs"]), "UPLOAD_PORT=" + strconv.Itoa(ports["upload"]),
		"VSCODE_PORT=" + strconv.Itoa(ports["ide"]), "SESSION_ID=7", "TINI_SUBREAPER=1",
	} {
		if !strings.Contains(env, line+"\n") {
			t.Errorf("the support container has no %s", line)
		}
	}
	if strings.Contains(env, "TTYD_CMD=") {
		t.Error("the support container starts the CLI itself, before the trust stores exist")
	}
}

func TestHostStartTheEnvironmentFile(t *testing.T) {
	f := newStartFixture(t)
	if r := f.start(f.payload()); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	info, err := os.Stat(host.EnvFile(f.state, "k"))
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Errorf("the environment file is %o, not 0600", info.Mode().Perm())
	}
	vars := envFile(t, f.state)
	kit := filepath.Join(f.kitRoot, "0123456789ab")
	want := map[string]string{
		"HOME":                    f.home,
		"PATH":                    kit + "/host-bin:" + kit + "/home/claude/.local/bin:" + host.DefaultPath,
		"COMPOSE_PROJECT_NAME":    "aixle-s7",
		"AIXLE_SUPPORT_CONTAINER": "aixle-k-7-support",
		"NODE_EXTRA_CA_CERTS":     "/home/claude/.mitmproxy/mitmproxy-ca-cert.pem",
		"API_TOKEN":               "s3cr3t-value",
		"COPILOT_AUTO_UPDATE":     "false",
		"SESSION_ID":              "7",
	}
	for k, v := range want {
		if vars[k] != v {
			t.Errorf("%s=%q, want %q", k, vars[k], v)
		}
	}
	if _, ok := vars["TTYD_CMD"]; ok {
		t.Error("the pane's command is in the agent's environment")
	}
	// The kit's script got the machine's paths for the trust files.
	script := strings.Join(f.daemon.created["aixle-k-7-kit"].Config.Entrypoint, " ")
	for _, part := range []string{"/host" + kit, filepath.Join(f.home, ".mitmproxy", host.CACertificate), filepath.Join(f.home, ".mitmproxy", host.CombinedBundle), kit + "/host-bin/http2-logger.js"} {
		if !strings.Contains(script, part) {
			t.Errorf("the kit's script has no %s: %s", part, script)
		}
	}
	if !slices.Equal(f.daemon.created["aixle-k-7-kit"].HostConfig.Binds, []string{"/:/host"}) {
		t.Errorf("kit binds %q", f.daemon.created["aixle-k-7-kit"].HostConfig.Binds)
	}
	// What the kit copied from the runtime's home is where the CLI looks for it.
	if target, err := os.Readlink(filepath.Join(f.home, ".cache", "copilot")); err != nil || target != kit+f.home+"/.cache/copilot" {
		t.Errorf("the home's link is %q, %v", target, err)
	}
	if f.exists(filepath.Join(f.home, "usr")) {
		t.Error("a kit path outside the home was linked into it")
	}
	homes, _ := host.ReadHomes(f.state)
	if !slices.Equal(homes, []string{f.home}) {
		t.Errorf("recorded homes %q", homes)
	}
}

func TestHostStartLogsNoValueOfTheEnvironment(t *testing.T) {
	f := newStartFixture(t)
	f.daemon.supportExits = true
	if r := f.start(f.payload()); r.Status != protocol.StatusError {
		t.Fatal("a support container that exits is not an error")
	}
	f2 := newStartFixture(t)
	if r := f2.start(f2.payload()); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	for _, logs := range []string{f.logs.String(), f2.logs.String()} {
		if strings.Contains(logs, "s3cr3t-value") {
			t.Errorf("a log line holds a value of env: %s", logs)
		}
	}
}

func TestHostStartTheSudoersDropIn(t *testing.T) {
	f := newStartFixture(t)
	p := f.payload()
	p["agent_sudo"] = true
	if r := f.start(p); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	raw, err := os.ReadFile(f.sudoers)
	if err != nil || string(raw) != "aixle-agent ALL=(ALL) NOPASSWD: ALL\n" {
		t.Fatalf("drop-in %q, %v", raw, err)
	}
	if info, _ := os.Stat(f.sudoers); info.Mode().Perm() != 0o440 {
		t.Errorf("drop-in mode %o", info.Mode().Perm())
	}
	if !slices.Contains(f.runs, "visudo -cf "+f.sudoers+".tmp") {
		t.Errorf("the drop-in was not checked before it was moved into place: %q", f.runs)
	}

	off := newStartFixture(t)
	off.write(off.sudoers, "aixle-agent ALL=(ALL) NOPASSWD: ALL\n")
	if r := off.start(off.payload()); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	if off.exists(off.sudoers) {
		t.Error("agent_sudo off left the drop-in")
	}

	none := newStartFixture(t)
	none.sudo = false
	p = none.payload()
	p["agent_sudo"] = true
	if r := none.start(p); r.Error == nil || r.Error.Class != host.ClassAgentSudoUnavailable {
		t.Fatalf("no sudo: %+v", r)
	}
	if len(none.daemon.created) != 0 {
		t.Error("a container was created for a session that cannot start")
	}
}

func TestHostStartRefusals(t *testing.T) {
	cases := []struct {
		name  string
		edit  func(f *startFixture, p map[string]any)
		class string
	}{
		{"no image", func(_ *startFixture, p map[string]any) { p["image"] = "" }, docker.ClassInvalidPayload},
		{"a relative home", func(_ *startFixture, p map[string]any) { p["home"] = "home/claude" }, docker.ClassInvalidPayload},
		{"no tunnel", func(_ *startFixture, p map[string]any) { delete(p, "tunnel") }, docker.ClassInvalidPayload},
		{"a null env", func(_ *startFixture, p map[string]any) { p["env"] = nil }, docker.ClassInvalidPayload},
		{"a null cli_version", func(_ *startFixture, p map[string]any) { p["cli_version"] = nil }, docker.ClassInvalidPayload},
		{"a null agent_sudo", func(_ *startFixture, p map[string]any) { p["agent_sudo"] = nil }, docker.ClassInvalidPayload},
		{"a bad variable", func(_ *startFixture, p map[string]any) { p["env"] = map[string]string{"A=B": "x"} }, docker.ClassInvalidPayload},
		{"the mitm port twice", func(_ *startFixture, p map[string]any) { p["mitm_port"] = p["proxy_port"] }, docker.ClassInvalidPayload},
		{"a low port", func(_ *startFixture, p map[string]any) { p["mitm_port"] = 80 }, docker.ClassInvalidPayload},
		{"no agent user", func(f *startFixture, _ map[string]any) {
			f.backend.Credential = func() (*syscall.Credential, error) { return nil, errors.New("no aixle-agent") }
		}, host.ClassHostNotReady},
		{"no workspace", func(f *startFixture, _ map[string]any) { os.RemoveAll(f.backend.Paths.Workspace) }, host.ClassHostNotReady},
		{"a home of another user", func(f *startFixture, _ map[string]any) {
			if err := os.MkdirAll(f.home, 0o755); err != nil {
				f.t.Fatal(err)
			}
			f.backend.AgentUID = ptr(os.Getuid() + 1)
		}, host.ClassHomeTaken},
		{"a port in use", func(f *startFixture, p map[string]any) {
			l, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				f.t.Fatal(err)
			}
			f.t.Cleanup(func() { l.Close() })
			p["mitm_port"] = l.Addr().(*net.TCPAddr).Port
		}, docker.ClassPortsInUse},
		{"another session's support container", func(f *startFixture, _ map[string]any) {
			f.fixture.daemon.add(fakeContainer{ID: "c9", Name: "aixle-k-9-support",
				Labels: map[string]string{docker.LabelEnvironment: "k", docker.LabelSession: "9", docker.LabelRole: host.RoleSupport},
				State:  container.State{Running: true, Status: container.StateRunning}})
		}, docker.ClassSessionMismatch},
		{"its own support container", func(f *startFixture, _ map[string]any) {
			f.fixture.daemon.add(fakeContainer{ID: "c7", Name: "aixle-k-7-support",
				Labels: map[string]string{docker.LabelEnvironment: "k", docker.LabelSession: "7", docker.LabelRole: host.RoleSupport},
				State:  container.State{Running: true, Status: container.StateRunning}})
		}, docker.ClassContainerExists},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newStartFixture(t)
			p := f.payload()
			tc.edit(f, p)
			r := f.start(p)
			if r.Error == nil || r.Error.Class != tc.class {
				t.Fatalf("got %+v, want %s", r, tc.class)
			}
			if len(f.daemon.created) != 0 {
				t.Errorf("created %v for a refused session", f.daemon.callList())
			}
		})
	}
}

func TestHostStartFailuresLeaveNothingRunning(t *testing.T) {
	cases := []struct {
		name  string
		edit  func(f *startFixture)
		class string
	}{
		{"the kit fails", func(f *startFixture) { f.daemon.kitExit = 2 }, host.ClassKitFailed},
		{"the support container exits", func(f *startFixture) { f.daemon.supportExits = true }, host.ClassSupportContainerUnusable},
		{"no CA", func(f *startFixture) { f.daemon.noCA = true; f.backend.ReadyTimeout = 100 * time.Millisecond }, host.ClassMitmNotReady},
		{"no namespaces", func(f *startFixture) {
			f.backend.ExecIn = func(context.Context, string, ...string) (int, string, error) {
				return 1, "reassociate to namespaces failed: Operation not permitted", nil
			}
		}, host.ClassSupportContainerUnusable},
		{"the proxy port is taken", func(f *startFixture) { f.proxy.busy = true }, docker.ClassProxyPortInUse},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newStartFixture(t)
			tc.edit(f)
			r := f.start(f.payload())
			if r.Error == nil || r.Error.Class != tc.class {
				t.Fatalf("got %+v, want %s", r, tc.class)
			}
			if held, _ := f.backend.HoldsSession(context.Background()); held {
				t.Errorf("a support container is left: %q", f.daemon.callList())
			}
			if len(f.tmuxSent) != 0 {
				t.Error("the CLI's command was sent")
			}
			if len(f.proxy.opened) > 0 && !slices.Contains(f.proxy.closed, 7) {
				t.Error("the proxy listener was left open")
			}
			if _, ok := f.serving.Authorize(7, 0); ok {
				t.Error("the tunnel serves the session")
			}
		})
	}
}

func TestHostStartWaitsForTheMitmPort(t *testing.T) {
	f := newStartFixture(t)
	p := f.payload()
	f.backend.Dialer = closedPortDialer{closed: p["mitm_port"].(int)}
	f.backend.ReadyTimeout = 100 * time.Millisecond
	r := f.start(p)
	if r.Error == nil || r.Error.Class != host.ClassMitmNotReady {
		t.Fatalf("got %+v, want %s", r, host.ClassMitmNotReady)
	}
	if !strings.Contains(r.Error.Message, strconv.Itoa(p["mitm_port"].(int))) {
		t.Errorf("the message does not name the port: %q", r.Error.Message)
	}
	if held, _ := f.backend.HoldsSession(context.Background()); held {
		t.Errorf("a support container is left: %q", f.daemon.callList())
	}
	if len(f.tmuxSent) != 0 {
		t.Error("the CLI's command was sent")
	}
	if !slices.Contains(f.proxy.closed, 7) {
		t.Error("the proxy listener was left open")
	}
	if _, ok := f.serving.Authorize(7, 0); ok {
		t.Error("the tunnel serves the session")
	}
}

func TestHostStartRemovesWhatACutCreateMade(t *testing.T) {
	for _, name := range []string{"aixle-k-7-kit", "aixle-k-7-support"} {
		t.Run(name, func(t *testing.T) {
			f := newStartFixture(t)
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			f.daemon.cutCreate, f.daemon.cancel = name, cancel
			id := int64(7)
			p := f.payload()
			raw, _ := json.Marshal(p)
			if r := f.backend.Handlers()["host.start"](ctx, &id, raw); r.Error == nil {
				t.Fatalf("a cut create answered %+v", r)
			}
			if !slices.Contains(f.daemon.callList(), "remove "+name) {
				t.Errorf("%s was not removed: %q", name, f.daemon.callList())
			}
			if held, _ := f.backend.HoldsSession(context.Background()); held {
				t.Error("a container is left")
			}
			// The name is free: a second start is not refused.
			f.daemon.cutCreate = ""
			if r := f.start(p); r.Status != protocol.StatusOK {
				t.Fatalf("the second start: %+v", r.Error)
			}
		})
	}
}

func TestHostStopClosesTheListenerAndTheTunnel(t *testing.T) {
	f := newStartFixture(t)
	p := f.payload()
	if r := f.start(p); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	tty := p["tunnel"].(map[string]any)["ports"].(map[string]int)["tty"]
	if _, ok := f.serving.Authorize(7, tty); !ok {
		t.Fatal("the tunnel does not serve the session's terminal")
	}
	if r := f.op("host.stop", map[string]any{}); r.Status != protocol.StatusOK {
		t.Fatalf("host.stop: %+v", r.Error)
	}
	if _, ok := f.serving.Authorize(7, tty); ok {
		t.Error("the tunnel still serves a stopped session")
	}
	if !slices.Contains(f.proxy.closed, 7) {
		t.Error("the proxy listener stays open")
	}
	if f.exists(host.EnvFile(f.state, "k")) {
		t.Error("the environment file outlives host.stop")
	}
}

func TestResumeServesARunningSessionAgain(t *testing.T) {
	f := newStartFixture(t)
	p := f.payload()
	if r := f.start(p); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	restarted := &tunnel.Serving{}
	proxy := &fakeProxy{}
	f.backend.Tunnel, f.backend.Proxy = restarted, proxy
	if err := f.backend.Resume(context.Background()); err != nil {
		t.Fatal(err)
	}
	tty := p["tunnel"].(map[string]any)["ports"].(map[string]int)["tty"]
	if _, ok := restarted.Authorize(7, tty); !ok {
		t.Error("the tunnel is not served again")
	}
	if want := "7@" + strconv.Itoa(p["proxy_port"].(int)); !slices.Equal(proxy.opened, []string{want}) {
		t.Errorf("listeners %q, want %s", proxy.opened, want)
	}
}

func TestResumeStopsASessionWithAnUnusableLabel(t *testing.T) {
	cases := []struct{ name, label, value string }{
		{"a malformed proxy label", docker.LabelProxyPort, "not-a-port"},
		{"a missing proxy label", docker.LabelProxyPort, ""},
		{"a malformed tunnel label", docker.LabelTunnelPorts, "1,2,x"},
		{"a tunnel label with too few ports", docker.LabelTunnelPorts, "40001,40002"},
		{"a malformed session label", docker.LabelSession, "seven"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newStartFixture(t)
			p := f.payload()
			if r := f.start(p); r.Status != protocol.StatusOK {
				t.Fatalf("host.start: %+v", r.Error)
			}
			tty := p["tunnel"].(map[string]any)["ports"].(map[string]int)["tty"]
			f.daemon.setLabel("aixle-k-7-support", tc.label, tc.value)
			restarted := &tunnel.Serving{}
			proxy := &fakeProxy{}
			f.backend.Tunnel, f.backend.Proxy = restarted, proxy
			if err := f.backend.Resume(context.Background()); err != nil {
				t.Fatal(err)
			}
			if !slices.Contains(f.daemon.stopped, "aixle-k-7-support") {
				t.Errorf("the support container was not stopped: %v", f.daemon.stopped)
			}
			if len(proxy.opened) != 0 {
				t.Errorf("listeners %q were opened for an unusable session", proxy.opened)
			}
			if _, ok := restarted.Authorize(7, tty); ok {
				t.Error("the tunnel serves an unusable session")
			}
		})
	}
}

func TestShutdownRemovesTheSessionAndItsSecrets(t *testing.T) {
	f := newStartFixture(t)
	if r := f.start(f.payload()); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	f.procs.pids = []int{4242}
	if err := f.backend.Shutdown(context.Background()); err != nil {
		t.Fatal(err)
	}
	if held, _ := f.backend.HoldsSession(context.Background()); held {
		t.Error("the support container is left")
	}
	if len(f.procs.pids) != 0 {
		t.Error("an agent process is left")
	}
	if f.exists(host.SessionDir(f.state, "k")) {
		t.Error("the session directory is left")
	}
	if !f.exists(f.home) {
		t.Error("the agent's home was removed")
	}
	raw, _ := json.Marshal(f.daemon.callList())
	if !strings.Contains(string(raw), "remove aixle-k-7-support") {
		t.Errorf("calls %s", raw)
	}
}

// A new or reset machine has no /workspace/repo or /workspace/outputs; a container
// session always has both, so host.start makes them for the agent.
func TestHostStartMakesTheWorkspaceDirectories(t *testing.T) {
	f := newStartFixture(t)
	if r := f.start(f.payload()); r.Status != protocol.StatusOK {
		t.Fatalf("host.start: %+v", r.Error)
	}
	for _, name := range []string{"repo", "outputs"} {
		dir := filepath.Join(f.backend.Paths.Workspace, name)
		if info, err := os.Stat(dir); err != nil || !info.IsDir() {
			t.Fatalf("%s is not a directory: %v", dir, err)
		}
		// The fixture's agent uid is the test process's own; the group is the agent's.
		given := slices.ContainsFunc(f.chowns.calls, func(c string) bool {
			return strings.HasPrefix(c, dir+" ") && strings.HasSuffix(c, ":1001")
		})
		if !given {
			t.Errorf("%s was not given to the agent: %v", dir, f.chowns.calls)
		}
	}
}
