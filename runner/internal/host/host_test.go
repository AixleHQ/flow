package host_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/moby/moby/api/types/container"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/host"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

type chowns struct {
	mu    sync.Mutex
	calls []string
}

func (c *chowns) chown(path string, uid, gid int) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.calls = append(c.calls, path+" "+itoa(uid)+":"+itoa(gid))
	return nil
}

func itoa(n int) string { return strconv.Itoa(n) }

type fixture struct {
	t       *testing.T
	daemon  *fakeDaemon
	backend *host.Backend
	dir     string
	state   string
	chowns  *chowns
	procs   *fakeProcs
	logs    *bytes.Buffer
}

type fakeProcs struct {
	mu   sync.Mutex
	pids []int
	// stubborn pids survive a kill.
	stubborn bool
}

func (p *fakeProcs) PIDs(int) ([]int, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return slices.Clone(p.pids), nil
}

func (p *fakeProcs) Kill(pid int) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.stubborn {
		return nil
	}
	p.pids = slices.DeleteFunc(p.pids, func(x int) bool { return x == pid })
	return nil
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	dir := t.TempDir()
	f := &fixture{t: t, dir: dir, state: t.TempDir(), chowns: &chowns{}, procs: &fakeProcs{}, logs: &bytes.Buffer{}}
	f.daemon = newFakeDaemon(filepath.Join(dir, "terminal_output.log"))
	f.daemon.add(fakeContainer{ID: "c1", Name: "aixle-k-7-support",
		Labels: map[string]string{docker.LabelEnvironment: "k", docker.LabelSession: "7", docker.LabelRole: host.RoleSupport},
		State:  container.State{Running: true, Status: container.StateRunning}})
	f.backend = &host.Backend{
		API: f.daemon, Key: "k", StateDir: f.state, Logger: slog.New(slog.NewTextHandler(f.logs, nil)),
		Chown:      f.chowns.chown,
		Credential: func() (*syscall.Credential, error) { return nil, nil },
		Processes:  f.procs,
		AgentUID:   ptr(os.Getuid()),
		Paths: &host.Paths{
			Workspace: filepath.Join(dir, "workspace"), TerminalLog: filepath.Join(dir, "terminal_output.log"),
			Temp: []string{filepath.Join(dir, "tmp")}, Emptied: []string{filepath.Join(dir, "mitm")}, Skel: filepath.Join(dir, "skel"),
		},
		Tmux: func(context.Context, string, ...string) (string, int, error) { return "0 \n", 0, nil },
	}
	return f
}

func (f *fixture) path(parts ...string) string {
	return filepath.Join(append([]string{f.dir}, parts...)...)
}

func (f *fixture) write(path, content string) {
	f.t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		f.t.Fatal(err)
	}
}

func (f *fixture) exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func (f *fixture) op(op string, payload any) protocol.Result {
	f.t.Helper()
	id := int64(7)
	raw, _ := json.Marshal(payload)
	return f.backend.Handlers()[op](context.Background(), &id, raw)
}

func (f *fixture) env(op string, payload any) protocol.Result {
	f.t.Helper()
	raw, _ := json.Marshal(payload)
	return f.backend.Handlers()[op](context.Background(), nil, raw)
}

func TestExecRunsWithTheSessionsEnvironmentFileOnly(t *testing.T) {
	f := newFixture(t)
	t.Setenv("RUNNER_SECRET", "must-not-reach-the-agent")
	if err := os.MkdirAll(host.SessionDir(f.state, "k"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(host.EnvFile(f.state, "k"), []byte("FROM_FILE=file\x00OVERRIDDEN=file\x00MULTI=a\nb\x00"), 0o600); err != nil {
		t.Fatal(err)
	}
	r := f.op("exec", map[string]any{
		"cmd": []string{"sh", "-c", `printf '%s|%s|%s|%s|%s|%s' "$FROM_FILE" "$OVERRIDDEN" "$RUNNER_SECRET" "$USER" "$(pwd)" "$MULTI"`},
		"env": map[string]string{"OVERRIDDEN": "payload"}, "cwd": f.dir,
	})
	wantOK(t, r)
	if got := text(r.Stdout); got != "file|payload||aixle-agent|"+f.dir+"|a\nb" {
		t.Fatalf("got %q", got)
	}
}

type discardUploader struct{}

func (discardUploader) Upload(context.Context, docker.UploadSlot, io.ReaderAt, int64) error {
	return nil
}

// A runner that stops while a command writes past the output cap into an upload
// spool returns only once the copy goroutines are done: under -race, closing the
// spool while they write fails the test.
func TestExecCancelledWhileWritingPastTheCapWaitsForTheCopies(t *testing.T) {
	f := newFixture(t)
	f.backend.Uploader = discardUploader{}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	id := int64(7)
	raw, _ := json.Marshal(map[string]any{
		"cmd": []string{"sh", "-c", "exec yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}, "cwd": f.dir, "timeout": 30,
		"uploads": map[string]any{"stdout": map[string]any{"id": "one", "url": "https://uploads.example.test/one", "max_bytes": 64 << 20}},
	})
	go func() {
		time.Sleep(500 * time.Millisecond)
		cancel()
	}()
	r := f.backend.Handlers()["exec"](ctx, &id, raw)
	wantClass(t, r, docker.ClassExecFailed)
	// No copy goroutine of the exec is left when it returns.
	buf := make([]byte, 1<<20)
	for _, stack := range strings.Split(string(buf[:runtime.Stack(buf, true)]), "\n\n") {
		if strings.Contains(stack, "io.Copy") && strings.Contains(stack, "Backend).RunExec.func") {
			t.Fatalf("a copy goroutine of the exec outlived it:\n%s", stack)
		}
	}
}

func TestExecWorksInTheWorkspaceByDefault(t *testing.T) {
	f := newFixture(t)
	if err := os.MkdirAll(f.backend.Paths.Workspace, 0o755); err != nil {
		t.Fatal(err)
	}
	r := f.op("exec", map[string]any{"cmd": []string{"pwd"}})
	wantOK(t, r)
	if strings.TrimSpace(text(r.Stdout)) != f.backend.Paths.Workspace {
		t.Fatalf("got %q", text(r.Stdout))
	}
}

func TestExecAnUnknownCommandIsExecFailed(t *testing.T) {
	f := newFixture(t)
	r := f.op("exec", map[string]any{"cmd": []string{"/no/such/command"}, "cwd": f.dir})
	wantClass(t, r, docker.ClassExecFailed)
}

func TestExecReportsASignalAsTheShellDoes(t *testing.T) {
	f := newFixture(t)
	r := f.op("exec", map[string]any{"cmd": []string{"sh", "-c", "kill -9 $$"}, "cwd": f.dir})
	wantOK(t, r)
	if r.ExitCode == nil || *r.ExitCode != 137 {
		t.Fatalf("got %v", r.ExitCode)
	}
}

func TestTheUIDMap(t *testing.T) {
	f := newFixture(t)
	cases := []struct {
		user  string
		class string
	}{
		{"", ""}, {"1001", ""}, {"aixle-agent", ""}, {"root", ""}, {"0", ""}, {"1001:1001", ""}, {"0:0", ""}, {"root:root", ""},
		{"claude", host.ClassForbiddenOwner}, {"1002", host.ClassForbiddenOwner}, {"1001:27", host.ClassForbiddenOwner}, {"nobody:0", host.ClassForbiddenOwner},
	}
	for _, c := range cases {
		t.Run(c.user, func(t *testing.T) {
			r := f.op("exec", map[string]any{"cmd": []string{"true"}, "user": c.user, "cwd": f.dir})
			if c.class == "" {
				wantOK(t, r)
				return
			}
			wantClass(t, r, c.class)
		})
	}
}

func TestWriteFileMapsItsOwner(t *testing.T) {
	f := newFixture(t)
	content := base64.StdEncoding.EncodeToString([]byte("x"))
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("a"), "content": content, "uid": 1001, "gid": 1001}))
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("b"), "content": content}))
	if len(f.chowns.calls) != 2 || !strings.HasSuffix(f.chowns.calls[0], " 1001:1001") || !strings.HasSuffix(f.chowns.calls[1], " 0:0") {
		t.Fatalf("chowns: %v", f.chowns.calls)
	}
	for _, p := range []map[string]any{
		{"path": f.path("c"), "content": content, "uid": 33},
		{"path": f.path("c"), "content": content, "gid": 33},
	} {
		wantClass(t, f.op("write_file", p), host.ClassForbiddenOwner)
	}
	if f.exists(f.path("c")) {
		t.Fatal("a refused owner left a file")
	}
}

func TestWriteFileGivesNewParentsUnderAHomeToTheFilesOwner(t *testing.T) {
	f := newFixture(t)
	home := f.path("home", "cursor")
	if err := host.RecordHome(f.state, home); err != nil {
		t.Fatal(err)
	}
	content := base64.StdEncoding.EncodeToString([]byte("x"))
	wantOK(t, f.op("write_file", map[string]any{"path": filepath.Join(home, ".cursor", "cli-config.json"), "content": content, "uid": 1001, "gid": 1001}))
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("workspace", "d", "x"), "content": content, "uid": 1001, "gid": 1001}))
	var dirs []string
	for _, c := range f.chowns.calls {
		if strings.HasSuffix(c, " 1001:1001") && !strings.Contains(c, ".aixle-") {
			dirs = append(dirs, strings.Fields(c)[0])
		}
	}
	if len(dirs) != 1 || dirs[0] != filepath.Join(home, ".cursor") {
		t.Fatalf("directories given to the agent: %v (calls %v)", dirs, f.chowns.calls)
	}
}

func TestWriteFileReplacesASymlinkAndLeavesItsTarget(t *testing.T) {
	f := newFixture(t)
	f.write(f.path("target"), "original")
	if err := os.Symlink(f.path("target"), f.path("link")); err != nil {
		t.Fatal(err)
	}
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("link"), "content": base64.StdEncoding.EncodeToString([]byte("new"))}))
	if got, _ := os.ReadFile(f.path("target")); string(got) != "original" {
		t.Fatalf("the write went through the link: %q", got)
	}
	if got, _ := os.ReadFile(f.path("link")); string(got) != "new" {
		t.Fatalf("got %q", got)
	}
	entries, _ := os.ReadDir(f.dir)
	for _, e := range entries {
		if strings.Contains(e.Name(), ".aixle-") {
			t.Fatalf("a temporary file is left: %s", e.Name())
		}
	}
}

func TestStatusReadsThePaneThroughTmux(t *testing.T) {
	f := newFixture(t)
	var asked []string
	cases := []struct {
		out   string
		code  int
		state string
		exit  any
	}{
		{"0 \n", 0, docker.StateRunning, nil},
		{"1 3\n", 0, docker.StateTerminated, 3},
		{"", 1, docker.StateStarting, nil},
	}
	for _, c := range cases {
		f.backend.Tmux = func(_ context.Context, id string, args ...string) (string, int, error) {
			asked = append(asked, id+" "+strings.Join(args, " "))
			return c.out, c.code, nil
		}
		r := f.op("status", map[string]any{})
		wantOK(t, r)
		if r.Data["state"] != c.state || (c.exit != nil && r.Data["exit_code"] != c.exit) {
			t.Fatalf("for %q: got %v", c.out, r.Data)
		}
	}
	if asked[0] != "c1 list-panes -t agent -F #{pane_dead} #{pane_dead_status}" {
		t.Fatalf("asked %q", asked[0])
	}
}

func TestStatusOfAContainerThatNeverStarted(t *testing.T) {
	f := newFixture(t)
	f.daemon.setState("c1", container.State{Status: container.StateCreated})
	r := f.op("status", map[string]any{})
	wantOK(t, r)
	if r.Data["state"] != docker.StateStarting {
		t.Fatalf("got %v", r.Data)
	}
}

func TestStopRemovesTheSupportContainerAndKeepsTheFiles(t *testing.T) {
	f := newFixture(t)
	f.write(f.path("workspace", "outputs", "result.txt"), "kept")
	wantOK(t, f.op("host.stop", map[string]any{}))
	if !slices.Equal(f.daemon.stopped, []string{"aixle-k-7-support"}) || !slices.Equal(f.daemon.removed, []string{"aixle-k-7-support"}) {
		t.Fatalf("stopped %v removed %v", f.daemon.stopped, f.daemon.removed)
	}
	if !f.exists(f.path("workspace", "outputs", "result.txt")) {
		t.Fatal("host.stop removed the agent's files")
	}
	wantClass(t, f.op("host.stop", map[string]any{}), docker.ClassNoSessionContainer)
	wantClass(t, f.op("host.stop", []int{1}), docker.ClassInvalidPayload)
}

func TestStopRemovesTheEnvironmentFileAndKeepsTheAgentsFiles(t *testing.T) {
	f := newFixture(t)
	f.write(host.EnvFile(f.state, "k"), "SECRET=value\x00")
	f.write(f.path("workspace", "outputs", "result.txt"), "kept")
	wantOK(t, f.op("host.stop", map[string]any{}))
	if f.exists(host.EnvFile(f.state, "k")) {
		t.Fatal("host.stop left the session's environment file")
	}
	if !f.exists(f.path("workspace", "outputs", "result.txt")) {
		t.Fatal("host.stop removed the agent's output")
	}
}

func TestStopWithoutASessionContainerLeavesTheEnvironmentFile(t *testing.T) {
	f := newFixture(t)
	f.write(host.EnvFile(f.state, "k"), "SECRET=value\x00")
	f.daemon.relabel("c1", "8")
	wantClass(t, f.op("host.stop", map[string]any{}), docker.ClassSessionMismatch)
	if !f.exists(host.EnvFile(f.state, "k")) {
		t.Fatal("a refused host.stop removed the environment file")
	}
}

func TestStopFailsWhenTheEnvironmentFileCannotBeRemoved(t *testing.T) {
	f := newFixture(t)
	// A non-empty directory in the file's place: os.Remove fails with an error other than not-exist.
	f.write(filepath.Join(host.EnvFile(f.state, "k"), "inner"), "x")
	wantClass(t, f.op("host.stop", map[string]any{}), docker.ClassDockerError)
	if len(f.daemon.stopped) != 0 {
		t.Fatalf("stopped %v", f.daemon.stopped)
	}
}

func TestStopRefusesAnotherSessionsContainer(t *testing.T) {
	f := newFixture(t)
	f.daemon.relabel("c1", "8")
	wantClass(t, f.op("host.stop", map[string]any{}), docker.ClassSessionMismatch)
	if len(f.daemon.removed) != 0 {
		t.Fatalf("removed %v", f.daemon.removed)
	}
}

func TestHandlersAreTheSessionOpsAndTheHostOps(t *testing.T) {
	f := newFixture(t)
	var got []string
	for name := range f.backend.Handlers() {
		got = append(got, name)
	}
	slices.Sort(got)
	want := []string{"batch", "env.reset", "env.scrub", "exec", "host.start", "host.stop", "logs", "read_file", "status", "write_file"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

// A host machine has the agent's files in four places, and a scrub treats each by
// its own rule (runner-host-mode.md §4.1).
func seedMachine(f *fixture) {
	f.write(f.path("workspace", "repo", "main.go"), "checkout")
	f.write(f.path("workspace", "outputs", "result.txt"), "output")
	f.write(f.path("workspace", ".aixle", "bin", "helper"), "helper")
	f.write(f.path("home", "claude", ".claude", "state.json"), "state")
	f.write(f.path("home", "claude", "notes.txt"), "notes")
	f.write(f.path("skel", ".bashrc"), "skeleton")
	f.write(f.path("tmp", "agent-file"), "x")
	f.write(f.path("tmp", "sub", "deeper", "agent-file"), "x")
	f.write(f.path("mitm", "http.log"), "log")
	f.write(f.path("terminal_output.log"), "pane")
	f.write(filepath.Join(host.SessionDir(f.state, "k"), "env"), "A=b\x00")
	f.write(filepath.Join(host.SessionDir(f.state, "k"), "mitm", "ca.pem"), "ca")
	if err := host.RecordHome(f.state, f.path("home", "claude")); err != nil {
		f.t.Fatal(err)
	}
}

func TestScrubKeepsTheCheckoutAndEmptiesTheRest(t *testing.T) {
	f := newFixture(t)
	seedMachine(f)
	f.procs.pids = []int{101, 102}

	r := f.env("env.scrub", map[string]any{"image": "agent:latest"})
	wantOK(t, r)

	if !f.exists(f.path("workspace", "repo", "main.go")) {
		t.Error("the scrub removed the checkout")
	}
	for _, gone := range []string{
		f.path("workspace", "outputs", "result.txt"), f.path("workspace", ".aixle", "bin"),
		f.path("home", "claude", ".claude"), f.path("home", "claude", "notes.txt"),
		f.path("tmp", "agent-file"), f.path("tmp", "sub"), f.path("mitm", "http.log"), f.path("terminal_output.log"),
		host.SessionDir(f.state, "k"),
	} {
		if f.exists(gone) {
			t.Errorf("%s is left", gone)
		}
	}
	for _, kept := range []string{f.path("workspace", "outputs"), f.path("workspace", ".aixle"), f.path("home", "claude"), f.path("tmp"), f.path("mitm")} {
		if !f.exists(kept) {
			t.Errorf("the directory %s was removed with its contents", kept)
		}
	}
	if got, _ := os.ReadFile(f.path("home", "claude", ".bashrc")); string(got) != "skeleton" {
		t.Errorf("the skeleton was not restored: %q", got)
	}
	if len(f.procs.pids) != 0 {
		t.Errorf("processes left: %v", f.procs.pids)
	}
	if r.Data["outputs_emptied"] != true || r.Data["killed_processes"] != 2 {
		t.Errorf("data: %v", r.Data)
	}
	if !slices.Equal(f.daemon.removed, []string{"aixle-k-7-support"}) {
		t.Errorf("removed %v", f.daemon.removed)
	}
	if !slices.ContainsFunc(f.chowns.calls, func(c string) bool {
		return strings.HasPrefix(c, f.path("home", "claude")+" ") && strings.HasSuffix(c, ":1001")
	}) {
		t.Errorf("the home was not given back to the agent: %v", f.chowns.calls)
	}
}

func TestResetWipesTheCheckoutToo(t *testing.T) {
	f := newFixture(t)
	seedMachine(f)
	wantOK(t, f.env("env.reset", map[string]any{}))
	entries, err := os.ReadDir(f.path("workspace"))
	if err != nil {
		t.Fatalf("the workspace directory itself must stay: %v", err)
	}
	if len(entries) != 0 {
		t.Fatalf("left in the workspace: %v", entries)
	}
	if f.exists(f.path("home", "claude", "notes.txt")) {
		t.Fatal("the home was not emptied")
	}
}

func TestScrubRemovesOnlyTheFilesTheAgentOwns(t *testing.T) {
	f := newFixture(t)
	seedMachine(f)
	// Nothing in the temp tree belongs to uid os.Getuid()+1.
	f.backend.AgentUID = ptr(os.Getuid() + 1)
	f.procs.pids = nil
	wantOK(t, f.env("env.scrub", map[string]any{}))
	if !f.exists(f.path("tmp", "agent-file")) || !f.exists(f.path("tmp", "sub", "deeper", "agent-file")) {
		t.Fatal("a file of another owner was removed")
	}
	// The mitm directory is emptied whoever owns what is in it.
	if f.exists(f.path("mitm", "http.log")) {
		t.Fatal("the mitm log is left")
	}
}

func TestScrubRemovesASymlinkedOutputsWithoutFollowingIt(t *testing.T) {
	f := newFixture(t)
	f.write(f.path("elsewhere", "precious"), "keep")
	if err := os.MkdirAll(f.path("workspace"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(f.path("elsewhere"), f.path("workspace", "outputs")); err != nil {
		t.Fatal(err)
	}
	wantOK(t, f.env("env.scrub", map[string]any{}))
	if !f.exists(f.path("elsewhere", "precious")) {
		t.Fatal("the scrub followed a link out of the workspace")
	}
}

func TestScrubRemovesTheComposeStackAndLeavesTheBareContainer(t *testing.T) {
	f := newFixture(t)
	project := map[string]string{host.LabelComposeProject: "aixle-s7"}
	f.daemon.add(fakeContainer{ID: "web", Name: "aixle-s7-web-1", Labels: project, State: container.State{Running: true}})
	f.daemon.add(fakeContainer{ID: "db", Name: "aixle-s7-db-1", Labels: map[string]string{host.LabelComposeProject: "aixle-s7", "x": "y"}})
	f.daemon.add(fakeContainer{ID: "labelled", Name: "by-session-label", Labels: map[string]string{docker.LabelSession: "7"}})
	f.daemon.add(fakeContainer{ID: "bare", Name: "bare-docker-run", Labels: map[string]string{}, State: container.State{Running: true}})
	f.daemon.add(fakeContainer{ID: "other", Name: "someone-elses-stack", Labels: map[string]string{host.LabelComposeProject: "their-app"}})
	f.daemon.volumes = []fakeObject{
		{Name: "aixle-s7_data", Labels: project},
		{Name: "their-app_data", Labels: map[string]string{host.LabelComposeProject: "their-app"}},
	}
	f.daemon.networks = []fakeObject{
		{ID: "n1", Name: "aixle-s7_default", Labels: project},
		{ID: "n2", Name: "their-app_default", Labels: map[string]string{host.LabelComposeProject: "their-app"}},
	}

	r := f.env("env.reset", map[string]any{})
	wantOK(t, r)

	slices.Sort(f.daemon.removed)
	if want := []string{"aixle-k-7-support", "aixle-s7-db-1", "aixle-s7-web-1", "by-session-label"}; !slices.Equal(f.daemon.removed, want) {
		t.Fatalf("removed %v, want %v", f.daemon.removed, want)
	}
	if !slices.Equal(f.daemon.removedVol, []string{"aixle-s7_data"}) || !slices.Equal(f.daemon.removedNet, []string{"n1"}) {
		t.Fatalf("volumes %v networks %v", f.daemon.removedVol, f.daemon.removedNet)
	}
	if r.Data["removed_volumes"].([]string)[0] != "aixle-s7_data" {
		t.Fatalf("data: %v", r.Data)
	}
}

func TestScrubFailsWhenTheAgentsProcessesWillNotDie(t *testing.T) {
	f := newFixture(t)
	f.procs.pids = []int{5}
	f.procs.stubborn = true
	f.backend.KillTimeout = 200_000_000
	r := f.env("env.scrub", map[string]any{})
	wantClass(t, r, docker.ClassScrubFailed)
	f = newFixture(t)
	f.procs.pids = []int{5}
	f.procs.stubborn = true
	f.backend.KillTimeout = 200_000_000
	wantClass(t, f.env("env.reset", map[string]any{}), docker.ClassResetFailed)
}

func TestScrubRefusesWithoutAKey(t *testing.T) {
	f := newFixture(t)
	f.backend.Key = ""
	wantClass(t, f.env("env.scrub", map[string]any{}), docker.ClassScrubFailed)
	if len(f.daemon.removed) != 0 {
		t.Fatal("a keyless scrub removed a container")
	}
}

func TestScrubRefusesAHomeItCouldNotHaveRecorded(t *testing.T) {
	f := newFixture(t)
	for _, home := range []string{"/", "/home", "relative/home", "/home/../etc"} {
		if err := host.RecordHome(f.state, home); err == nil {
			t.Errorf("RecordHome accepted %q", home)
		}
	}
	// A record edited by hand is refused when it is used.
	if err := os.WriteFile(filepath.Join(f.state, "host-homes"), []byte("/\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	wantClass(t, f.env("env.scrub", map[string]any{}), docker.ClassScrubFailed)
}

func TestScrubReplacesAHomeThatIsALink(t *testing.T) {
	f := newFixture(t)
	f.write(f.path("elsewhere", "precious"), "keep")
	home := f.path("home", "claude")
	if err := os.MkdirAll(filepath.Dir(home), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(f.path("elsewhere"), home); err != nil {
		t.Fatal(err)
	}
	if err := host.RecordHome(f.state, home); err != nil {
		t.Fatal(err)
	}
	wantOK(t, f.env("env.scrub", map[string]any{}))
	if !f.exists(f.path("elsewhere", "precious")) {
		t.Fatal("the scrub emptied what the link pointed to")
	}
	if info, err := os.Lstat(home); err != nil || !info.IsDir() {
		t.Fatalf("the home is not a directory again: %v", err)
	}
}

func TestRecordHomeIsIdempotent(t *testing.T) {
	state := t.TempDir()
	for range 3 {
		if err := host.RecordHome(state, "/home/claude"); err != nil {
			t.Fatal(err)
		}
	}
	if err := host.RecordHome(state, "/home/codex"); err != nil {
		t.Fatal(err)
	}
	homes, err := host.ReadHomes(state)
	if err != nil || !slices.Equal(homes, []string{"/home/claude", "/home/codex"}) {
		t.Fatalf("got %v, %v", homes, err)
	}
}

func TestHoldsSession(t *testing.T) {
	f := newFixture(t)
	held, err := f.backend.HoldsSession(context.Background())
	if err != nil || !held {
		t.Fatalf("got %v, %v", held, err)
	}
	f.daemon.drop("c1")
	held, err = f.backend.HoldsSession(context.Background())
	if err != nil || held {
		t.Fatalf("got %v, %v", held, err)
	}
}

func TestExecLeavesNoSecretInTheRunnersLog(t *testing.T) {
	f := newFixture(t)
	f.op("exec", map[string]any{"cmd": []string{"true"}, "env": map[string]string{"TOKEN": "s3cret-value"}, "cwd": f.dir})
	f.env("env.scrub", map[string]any{})
	if strings.Contains(f.logs.String(), "s3cret-value") {
		t.Fatal("a payload value reached the log")
	}
}

func ptr(n int) *int { return &n }

// The runner's own tmux calls are plain execs, so they must carry the socket
// directory that the support container's entrypoint chose.
func TestTmuxExecSetsTmuxTmpdir(t *testing.T) {
	f := newFixture(t)
	f.backend.Tmux = nil
	f.op("status", map[string]any{})
	f.daemon.mu.Lock()
	defer f.daemon.mu.Unlock()
	found := false
	for _, x := range f.daemon.execs {
		if len(x.opts.Cmd) > 0 && x.opts.Cmd[0] == "tmux" {
			found = true
			if !slices.Contains(x.opts.Env, "TMUX_TMPDIR=/dev/shm/tmux") {
				t.Errorf("tmux exec env = %v, want TMUX_TMPDIR=/dev/shm/tmux", x.opts.Env)
			}
		}
	}
	if !found {
		t.Fatal("status ran no tmux exec")
	}
}
