package host_test

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/moby/moby/api/types/container"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/host"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// The contract suite: the session-op cases of docker/session_test.go run against both
// backends through docker.SessionOps, one matrix with two columns (runner-host-mode.md
// §7). The fake daemon's "container" is the machine itself (fake_test.go), so one set
// of paths serves both columns. A divergence between the backends is a failing case.

const sessionID = 7

type column struct {
	name string
	// ops are the handlers the loop would call.
	ops map[string]docker.Handler
	dir string
	// logPath is where the pane's output file is for this column.
	logPath string
	// stop makes the session's container no longer run, as an agent that ended.
	stop func()
	// remove removes the session's container.
	remove func()
	// relabel puts another session on the container.
	relabel func(id string)
}

func columns(t *testing.T) []column {
	t.Helper()
	return []column{dockerColumn(t), hostColumn(t)}
}

func dockerColumn(t *testing.T) column {
	dir := t.TempDir()
	logPath := filepath.Join(dir, "terminal_output.log")
	d := newFakeDaemon(logPath)
	d.add(fakeContainer{ID: "c1", Name: "aixle-k-7", Labels: map[string]string{docker.LabelEnvironment: "k", docker.LabelSession: "7"},
		State: container.State{Running: true, Status: container.StateRunning}})
	env := &docker.Environment{API: dockerAPI{d: d}, Key: "k", StateDir: t.TempDir()}
	return column{name: "docker", ops: env.Handlers(), dir: dir, logPath: logPath,
		stop:    func() { d.setState("c1", container.State{Status: container.StateExited}) },
		remove:  func() { d.drop("c1") },
		relabel: func(id string) { d.relabel("c1", id) },
	}
}

func hostColumn(t *testing.T) column {
	dir := t.TempDir()
	logPath := filepath.Join(dir, "terminal_output.log")
	d := newFakeDaemon(logPath)
	d.add(fakeContainer{ID: "c1", Name: "aixle-k-7-support", Labels: map[string]string{docker.LabelEnvironment: "k", docker.LabelSession: "7", docker.LabelRole: host.RoleSupport},
		State: container.State{Running: true, Status: container.StateRunning}})
	b := &host.Backend{API: d, Key: "k", StateDir: t.TempDir(),
		Chown:      func(string, int, int) error { return nil },
		Credential: func() (*syscall.Credential, error) { return nil, nil },
		Paths:      &host.Paths{Workspace: dir, TerminalLog: logPath},
		Tmux:       func(context.Context, string, ...string) (string, int, error) { return "0 \n", 0, nil },
	}
	return column{name: "host", ops: b.Handlers(), dir: dir, logPath: logPath,
		stop:    func() { d.setState("c1", container.State{Status: container.StateExited}) },
		remove:  func() { d.drop("c1") },
		relabel: func(id string) { d.relabel("c1", id) },
	}
}

func (c column) run(t *testing.T, op string, session *int64, payload any) protocol.Result {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	handler, ok := c.ops[op]
	if !ok {
		t.Fatalf("%s has no handler for %s", c.name, op)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	return handler(ctx, session, raw)
}

func (c column) do(t *testing.T, op string, payload any) protocol.Result {
	id := int64(sessionID)
	return c.run(t, op, &id, payload)
}

func (c column) path(name string) string { return filepath.Join(c.dir, name) }

func eachColumn(t *testing.T, fn func(t *testing.T, c column)) {
	for _, c := range columns(t) {
		t.Run(c.name, func(t *testing.T) { fn(t, c) })
	}
}

func wantOK(t *testing.T, r protocol.Result) {
	t.Helper()
	if r.Status != protocol.StatusOK {
		t.Fatalf("want an ok result, got %+v (error %+v)", r, r.Error)
	}
}

func wantClass(t *testing.T, r protocol.Result, class string) {
	t.Helper()
	if r.Status != protocol.StatusError || r.Error == nil || r.Error.Class != class {
		t.Fatalf("want error class %q, got %+v (error %+v)", class, r, r.Error)
	}
}

func text(p *string) string {
	if p == nil {
		return "<nil>"
	}
	return *p
}

func TestContractExec(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "exec", map[string]any{"cmd": []string{"sh", "-c", "echo out; echo err >&2; exit 3"}, "cwd": c.dir})
		wantOK(t, r)
		if r.ExitCode == nil || *r.ExitCode != 3 || text(r.Stdout) != "out\n" || text(r.Stderr) != "err\n" {
			t.Fatalf("got exit %v stdout %q stderr %q", r.ExitCode, text(r.Stdout), text(r.Stderr))
		}
		if r.Data["stdout_truncated"] != false || r.Data["stderr_truncated"] != false {
			t.Fatalf("truncated flags: %v", r.Data)
		}
	})
}

func TestContractExecEnvAndStdin(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "exec", map[string]any{
			"cmd": []string{"sh", "-c", "cat; echo $GREETING"}, "env": map[string]string{"GREETING": "hello"}, "stdin": "from stdin\n", "cwd": c.dir,
		})
		wantOK(t, r)
		if text(r.Stdout) != "from stdin\nhello\n" {
			t.Fatalf("got %q", text(r.Stdout))
		}
	})
}

func TestContractExecOutputCap(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "exec", map[string]any{"cmd": []string{"sh", "-c", "head -c 2097152 /dev/zero | tr '\\0' x; echo e >&2"}, "cwd": c.dir})
		wantOK(t, r)
		if len(text(r.Stdout)) != docker.OutputCap || r.Data["stdout_truncated"] != true || r.Data["stderr_truncated"] != false {
			t.Fatalf("stdout %d bytes, data %v", len(text(r.Stdout)), r.Data)
		}
	})
}

func TestContractExecTimeout(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		start := time.Now()
		r := c.do(t, "exec", map[string]any{"cmd": []string{"sh", "-c", "echo before; sleep 30"}, "timeout": 1, "cwd": c.dir})
		wantClass(t, r, docker.ClassExecTimeout)
		if r.ExitCode == nil || *r.ExitCode != 124 {
			t.Fatalf("want exit 124, got %v", r.ExitCode)
		}
		if time.Since(start) > 10*time.Second {
			t.Fatalf("the command was not ended: %s", time.Since(start))
		}
	})
}

func TestContractExecDeadline(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		id := int64(sessionID)
		raw, _ := json.Marshal(map[string]any{"cmd": []string{"sleep", "30"}, "cwd": c.dir})
		ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
		ctx = protocol.WithOpDeadline(ctx, time.Now().Add(1500*time.Millisecond))
		r := c.ops["exec"](ctx, &id, raw)
		wantClass(t, r, docker.ClassExecTimeout)
		if !strings.Contains(r.Error.Message, "deadline_at") {
			t.Fatalf("the message does not name the deadline: %s", r.Error.Message)
		}
	})
}

func TestContractExecInvalid(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		wantClass(t, c.do(t, "exec", map[string]any{"cmd": []string{}}), docker.ClassInvalidPayload)
		wantClass(t, c.do(t, "exec", map[string]any{"cmd": []string{"true"}, "cwd": "relative"}), docker.ClassInvalidPayload)
		wantClass(t, c.do(t, "exec", map[string]any{"cmd": []string{"true"}, "timeout": -1}), docker.ClassInvalidPayload)
	})
}

func TestContractWriteAndReadFile(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		path := c.path("deep/dir/note.txt")
		content := base64.StdEncoding.EncodeToString([]byte("héllo\n"))
		wantOK(t, c.do(t, "write_file", map[string]any{"path": path, "content": content, "mode": 0o640}))
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != 0o640 {
			t.Fatalf("mode %v", info.Mode().Perm())
		}
		r := c.do(t, "read_file", map[string]any{"path": path})
		wantOK(t, r)
		if r.Data["content"] != content || r.Data["size"] != 7 {
			t.Fatalf("got %v", r.Data)
		}
		// An existing file is replaced.
		wantOK(t, c.do(t, "write_file", map[string]any{"path": path, "content": ""}))
		r = c.do(t, "read_file", map[string]any{"path": path})
		wantOK(t, r)
		if r.Data["size"] != 0 {
			t.Fatalf("got %v", r.Data)
		}
	})
}

func TestContractWriteFileRefusals(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		wantClass(t, c.do(t, "write_file", map[string]any{"path": c.path("a")}), docker.ClassInvalidPayload)
		wantClass(t, c.do(t, "write_file", map[string]any{"path": "relative", "content": ""}), docker.ClassInvalidPayload)
		wantClass(t, c.do(t, "write_file", map[string]any{"path": c.path("a"), "content": "!!"}), docker.ClassInvalidPayload)
		wantClass(t, c.do(t, "write_file", map[string]any{"path": c.path("a"), "content": "", "mode": 99999}), docker.ClassInvalidPayload)
		if _, err := os.Stat(c.path("a")); err == nil {
			t.Fatal("a refused write left a file")
		}
	})
}

func TestContractReadFileErrors(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		wantClass(t, c.do(t, "read_file", map[string]any{"path": c.path("missing")}), docker.ClassFileNotFound)
		wantClass(t, c.do(t, "read_file", map[string]any{"path": c.dir}), docker.ClassNotAFile)
		wantClass(t, c.do(t, "read_file", map[string]any{"path": "relative"}), docker.ClassInvalidPayload)

		big := make([]byte, docker.OutputCap+1)
		if err := os.WriteFile(c.path("big"), big, 0o644); err != nil {
			t.Fatal(err)
		}
		wantClass(t, c.do(t, "read_file", map[string]any{"path": c.path("big")}), docker.ClassFileTooLarge)
		exact := big[:docker.OutputCap]
		if err := os.WriteFile(c.path("exact"), exact, 0o644); err != nil {
			t.Fatal(err)
		}
		r := c.do(t, "read_file", map[string]any{"path": c.path("exact")})
		wantOK(t, r)
		if r.Data["size"] != docker.OutputCap {
			t.Fatalf("got size %v", r.Data["size"])
		}
	})
}

func TestContractReadFileFollowsOneSymlink(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		if err := os.WriteFile(c.path("target"), []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(c.path("target"), c.path("link")); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(c.path("link"), c.path("link2")); err != nil {
			t.Fatal(err)
		}
		r := c.do(t, "read_file", map[string]any{"path": c.path("link")})
		wantOK(t, r)
		if r.Data["content"] != base64.StdEncoding.EncodeToString([]byte("x")) {
			t.Fatalf("got %v", r.Data)
		}
		wantClass(t, c.do(t, "read_file", map[string]any{"path": c.path("link2")}), docker.ClassNotAFile)
	})
}

func TestContractBatch(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "batch", map[string]any{"ops": []map[string]any{
			{"op": "write_file", "payload": map[string]any{"path": c.path("b.txt"), "content": base64.StdEncoding.EncodeToString([]byte("batched"))}},
			{"op": "exec", "payload": map[string]any{"cmd": []string{"cat", "b.txt"}, "cwd": c.dir}},
			{"op": "read_file", "payload": map[string]any{"path": c.path("b.txt")}},
		}})
		wantOK(t, r)
		results := r.Data["results"].([]protocol.Result)
		if len(results) != 3 || text(results[1].Stdout) != "batched" {
			t.Fatalf("got %+v", results)
		}
	})
}

func TestContractBatchStopsAtFirstFailure(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "batch", map[string]any{"ops": []map[string]any{
			{"op": "exec", "payload": map[string]any{"cmd": []string{"sh", "-c", "exit 2"}, "cwd": c.dir}},
			{"op": "write_file", "payload": map[string]any{"path": c.path("never"), "content": ""}},
		}})
		wantClass(t, r, docker.ClassBatchStepFailed)
		if got := len(r.Data["results"].([]protocol.Result)); got != 1 {
			t.Fatalf("want one result, got %d", got)
		}
		if _, err := os.Stat(c.path("never")); err == nil {
			t.Fatal("a step after the failure ran")
		}
	})
}

func TestContractBatchInvalidRunsNothing(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "batch", map[string]any{"ops": []map[string]any{
			{"op": "write_file", "payload": map[string]any{"path": c.path("first"), "content": ""}},
			{"op": "batch", "payload": map[string]any{}},
		}})
		wantClass(t, r, docker.ClassInvalidPayload)
		if _, err := os.Stat(c.path("first")); err == nil {
			t.Fatal("an invalid batch ran its first step")
		}
		wantClass(t, c.do(t, "batch", map[string]any{"ops": []any{}}), docker.ClassInvalidPayload)
	})
}

func TestContractStatus(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "status", map[string]any{})
		wantOK(t, r)
		if r.Data["state"] != docker.StateRunning {
			t.Fatalf("got %v", r.Data)
		}
		c.stop()
		r = c.do(t, "status", map[string]any{})
		wantOK(t, r)
		if r.Data["state"] != docker.StateTerminated {
			t.Fatalf("got %v", r.Data)
		}
		c.remove()
		r = c.do(t, "status", map[string]any{})
		wantOK(t, r)
		if r.Data["state"] != docker.StateMissing {
			t.Fatalf("got %v", r.Data)
		}
	})
}

func TestContractLogs(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		r := c.do(t, "logs", map[string]any{})
		wantOK(t, r)
		if r.Data["tail"] != "" || r.Data["size"] != int64(0) && r.Data["size"] != 0 || r.Data["truncated"] != false {
			t.Fatalf("an absent file: %v", r.Data)
		}
		if err := os.WriteFile(c.logPath, []byte("é0123456789"), 0o644); err != nil {
			t.Fatal(err)
		}
		r = c.do(t, "logs", map[string]any{"bytes": 5})
		wantOK(t, r)
		if r.Data["tail"] != "56789" || r.Data["truncated"] != true {
			t.Fatalf("got %v", r.Data)
		}
		r = c.do(t, "logs", map[string]any{"bytes": 11})
		wantOK(t, r)
		// 12 bytes in the file: the cut lands inside the é, which is dropped.
		if r.Data["tail"] != "0123456789" || r.Data["truncated"] != true {
			t.Fatalf("got %v", r.Data)
		}
		wantClass(t, c.do(t, "logs", map[string]any{"bytes": docker.OutputCap + 1}), docker.ClassInvalidPayload)
	})
}

func TestContractSessionRules(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		// No session in the envelope: nothing runs.
		r := c.run(t, "exec", nil, map[string]any{"cmd": []string{"true"}})
		wantClass(t, r, docker.ClassSessionRequired)
		zero := int64(0)
		wantClass(t, c.run(t, "status", &zero, map[string]any{}), docker.ClassSessionRequired)

		// Another session's container is not touched, by any session op.
		other := int64(8)
		for op, payload := range map[string]any{
			"exec":       map[string]any{"cmd": []string{"touch", c.path("touched")}, "cwd": c.dir},
			"write_file": map[string]any{"path": c.path("touched"), "content": ""},
			"read_file":  map[string]any{"path": c.path("touched")},
			"status":     map[string]any{},
			"logs":       map[string]any{},
		} {
			wantClass(t, c.run(t, op, &other, payload), docker.ClassSessionMismatch)
		}
		// Every step of a batch is checked the same way.
		b := c.run(t, "batch", &other, map[string]any{"ops": []map[string]any{{"op": "exec", "payload": map[string]any{"cmd": []string{"touch", c.path("touched")}, "cwd": c.dir}}}})
		wantClass(t, b, docker.ClassBatchStepFailed)
		wantClass(t, b.Data["results"].([]protocol.Result)[0], docker.ClassSessionMismatch)
		if _, err := os.Stat(c.path("touched")); err == nil {
			t.Fatal("an op of another session ran")
		}
	})
}

func TestContractWithoutSessionContainer(t *testing.T) {
	eachColumn(t, func(t *testing.T, c column) {
		if err := os.WriteFile(c.path("kept"), []byte("kept"), 0o644); err != nil {
			t.Fatal(err)
		}
		c.stop()
		// exec needs the container running; the file ops and logs only need it to exist.
		wantClass(t, c.do(t, "exec", map[string]any{"cmd": []string{"true"}, "cwd": c.dir}), docker.ClassNoSessionContainer)
		wantOK(t, c.do(t, "read_file", map[string]any{"path": c.path("kept")}))
		wantOK(t, c.do(t, "write_file", map[string]any{"path": c.path("more"), "content": ""}))
		wantOK(t, c.do(t, "logs", map[string]any{}))
		wantClass(t, c.do(t, "batch", map[string]any{"ops": []map[string]any{{"op": "exec", "payload": map[string]any{"cmd": []string{"true"}, "cwd": c.dir}}}}), docker.ClassBatchStepFailed)

		c.remove()
		for op, payload := range map[string]any{
			"exec":       map[string]any{"cmd": []string{"true"}, "cwd": c.dir},
			"write_file": map[string]any{"path": c.path("x"), "content": ""},
			"read_file":  map[string]any{"path": c.path("kept")},
			"logs":       map[string]any{},
		} {
			wantClass(t, c.do(t, op, payload), docker.ClassNoSessionContainer)
		}
		if _, err := os.Stat(c.path("x")); err == nil {
			t.Fatal("a write reached a machine with no session container")
		}
	})
}
