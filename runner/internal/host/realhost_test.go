//go:build realhost

package host_test

// The real-OS suite (runner-host-mode.md §7): the backend against a real machine, not a
// fake. It needs root and the user `aixle-agent` (uid 1001), which `aixle-runner service
// install --host-sessions` creates; the daemon is still the fake one, because what is
// under test is the machine: the uid the commands run as, the owner of the files, and
// the processes a scrub ends. Run it on a Coder workspace or a CI container:
//
//	sudo go test -tags realhost ./internal/host -run RealHost -v

import (
	"encoding/base64"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/aixlehq/aixle-runner/internal/host"
	"github.com/aixlehq/aixle-runner/internal/hostmode"
)

func realHost(t *testing.T) *fixture {
	t.Helper()
	if os.Geteuid() != 0 {
		t.Skip("the real-OS suite runs as root")
	}
	u, err := user.Lookup(hostmode.AgentUser)
	if err != nil || u.Uid != strconv.Itoa(hostmode.AgentUID) {
		t.Skipf("the user %s (uid %d) does not exist: run `aixle-runner service install --host-sessions`", hostmode.AgentUser, hostmode.AgentUID)
	}
	f := newFixture(t)
	// A directory the agent can walk into, unlike t.TempDir's root-only parent.
	dir, err := os.MkdirTemp("", "realhost-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	if err := os.Chmod(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	f.dir = dir
	f.daemon.logPath = filepath.Join(dir, "terminal_output.log")
	f.backend.Chown, f.backend.Credential, f.backend.Processes, f.backend.AgentUID = nil, nil, nil, nil
	f.backend.Paths = &host.Paths{
		Workspace: filepath.Join(dir, "workspace"), TerminalLog: f.daemon.logPath,
		Temp: []string{filepath.Join(dir, "tmp")}, Emptied: []string{filepath.Join(dir, "mitm")}, Skel: filepath.Join(dir, "skel"),
	}
	for _, d := range []string{"workspace", "tmp", "mitm", "skel"} {
		if err := os.MkdirAll(filepath.Join(dir, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

func ownerOf(t *testing.T, path string) int {
	t.Helper()
	info, err := os.Lstat(path)
	if err != nil {
		t.Fatal(err)
	}
	return int(info.Sys().(*syscall.Stat_t).Uid)
}

func TestRealHostExecRunsAsTheAgent(t *testing.T) {
	f := realHost(t)
	t.Setenv("RUNNER_SECRET", "must-not-reach-the-agent")
	r := f.op("exec", map[string]any{"cmd": []string{"sh", "-c", "id -u; id -g; id -Gn; echo secret=$RUNNER_SECRET; pwd"}})
	wantOK(t, r)
	lines := strings.Split(strings.TrimSpace(text(r.Stdout)), "\n")
	if lines[0] != "1001" || lines[1] != "1001" || lines[3] != "secret=" || lines[4] != f.backend.Paths.Workspace {
		t.Fatalf("got %q", lines)
	}
	if g, err := user.LookupGroup("docker"); err == nil && g != nil && !strings.Contains(lines[2], "docker") {
		t.Fatalf("the agent lacks the docker group: %s", lines[2])
	}

	r = f.op("exec", map[string]any{"cmd": []string{"id", "-u"}, "user": "root"})
	wantOK(t, r)
	if strings.TrimSpace(text(r.Stdout)) != "0" {
		t.Fatalf("got %q", text(r.Stdout))
	}
}

func TestRealHostWriteFileOwners(t *testing.T) {
	f := realHost(t)
	content := base64.StdEncoding.EncodeToString([]byte("x"))
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("workspace", "a", "agent.txt"), "content": content, "uid": 1001, "gid": 1001, "mode": 0o600}))
	wantOK(t, f.op("write_file", map[string]any{"path": f.path("workspace", "root.txt"), "content": content}))
	if ownerOf(t, f.path("workspace", "a", "agent.txt")) != 1001 || ownerOf(t, f.path("workspace", "root.txt")) != 0 {
		t.Fatal("wrong owners")
	}
	// Missing parents are root's, as the archive API makes them in a container.
	if ownerOf(t, f.path("workspace", "a")) != 0 {
		t.Fatal("a parent directory is not root's")
	}
	// The agent can write where it is the owner, and not into root's directory.
	r := f.op("exec", map[string]any{"cmd": []string{"sh", "-c", "echo mine > agent.txt && ! echo no > ../root.txt"}, "cwd": f.path("workspace", "a")})
	wantOK(t, r)
	if r.ExitCode == nil || *r.ExitCode != 0 {
		t.Fatalf("got %v %q", r.ExitCode, text(r.Stderr))
	}
}

func TestRealHostScrubEndsTheAgentsProcessesAndFiles(t *testing.T) {
	f := realHost(t)
	// A process that outlives its exec, as `nohup` and `setsid` children do.
	wantOK(t, f.op("exec", map[string]any{"cmd": []string{"sh", "-c", "setsid nohup sleep 600 >/dev/null 2>&1 &"}}))
	wantOK(t, f.op("exec", map[string]any{"cmd": []string{"sh", "-c", "mkdir -p " + f.path("tmp", "sub") + " && touch " + f.path("tmp", "sub", "mine") + " " + f.path("workspace", "mine")}}))
	f.write(f.path("tmp", "rootfile"), "root's")
	f.write(f.path("workspace", "repo", "checkout"), "kept")
	if out, _ := exec.Command("pgrep", "-u", "1001", "-x", "sleep").Output(); strings.TrimSpace(string(out)) == "" {
		t.Fatal("the agent's background process is not running")
	}

	wantOK(t, f.env("env.scrub", map[string]any{}))

	deadline := time.Now().Add(5 * time.Second)
	for {
		out, _ := exec.Command("pgrep", "-u", "1001").Output()
		if strings.TrimSpace(string(out)) == "" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("processes of uid 1001 are left: %s", out)
		}
		time.Sleep(100 * time.Millisecond)
	}
	if f.exists(f.path("tmp", "sub")) {
		t.Fatal("the agent's directory in tmp is left")
	}
	if !f.exists(f.path("tmp", "rootfile")) {
		t.Fatal("a root-owned file was removed")
	}
	if !f.exists(f.path("workspace", "repo", "checkout")) {
		t.Fatal("the checkout was removed")
	}
	if len(f.daemon.removed) != 1 {
		t.Fatalf("removed %v", f.daemon.removed)
	}
}
