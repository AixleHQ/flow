package host

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/hostmode"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// DefaultPath is the PATH of a command whose environment file names none.
const DefaultPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

// drainGrace is how long `exec` keeps reading the output of a command that has
// ended: a daemon that the command left running holds the pipes open, and its
// output is not the command's.
const drainGrace = time.Second

// RunExec is `exec`: the command runs on the machine as the agent user (or root,
// when the op's `user` says so) with the session's environment file, no TTY, the
// payload's stdin written and closed, and the working directory `/workspace` unless
// the payload names one. Its whole process group is ended with the timeout, as
// coreutils `timeout` does it in a container.
func (b *Backend) RunExec(ctx context.Context, sessionID int64, p docker.ExecPayload) protocol.Result {
	if _, r := b.requireSession(ctx, sessionID, true); r != nil {
		return *r
	}
	uid, gid, r := mapUser(p.User)
	if r != nil {
		return *r
	}
	cred, err := b.credential(uid, gid)
	if err != nil {
		return protocol.ErrorResult(docker.ClassExecFailed, "the agent user is not usable: "+err.Error())
	}
	env, err := b.commandEnv(uid, p.Env)
	if err != nil {
		return protocol.ErrorResult(docker.ClassExecFailed, "reading the session's environment file failed: "+err.Error())
	}

	timeout, byDeadline := docker.ExecTimeout(ctx, p)
	argv := docker.TimeoutCommand(p.Cmd, timeout)
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Env = env
	cmd.Dir = p.Cwd
	if cmd.Dir == "" {
		cmd.Dir = b.paths().Workspace
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Credential: cred}

	var stdin *os.File
	if p.Stdin != nil {
		pr, pw, err := os.Pipe()
		if err != nil {
			return protocol.ErrorResult(docker.ClassExecFailed, "creating the exec failed: "+err.Error())
		}
		cmd.Stdin = pr
		defer pr.Close()
		stdin = pw
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		return protocol.ErrorResult(docker.ClassExecFailed, "creating the exec failed: "+err.Error())
	}
	errR, errW, err := os.Pipe()
	if err != nil {
		outR.Close()
		outW.Close()
		return protocol.ErrorResult(docker.ClassExecFailed, "creating the exec failed: "+err.Error())
	}
	cmd.Stdout, cmd.Stderr = outW, errW

	runCtx, cancel := docker.ExecGuard(ctx, timeout)
	defer cancel()
	started := time.Now()
	startErr := cmd.Start()
	outW.Close()
	errW.Close()
	if startErr != nil {
		outR.Close()
		errR.Close()
		if stdin != nil {
			stdin.Close()
		}
		return protocol.ErrorResult(docker.ClassExecFailed, "starting the exec failed: "+startErr.Error())
	}
	if stdin != nil {
		go func() {
			_, _ = io.Copy(stdin, strings.NewReader(*p.Stdin))
			_ = stdin.Close()
		}()
	}

	capture := docker.NewExecCapture(p)
	defer capture.Close()
	var copied sync.WaitGroup
	for _, s := range []struct {
		from *os.File
		to   io.Writer
	}{{outR, capture.Stdout()}, {errR, capture.Stderr()}} {
		copied.Add(1)
		go func() {
			defer copied.Done()
			_, _ = io.Copy(s.to, s.from)
		}()
	}
	waited := make(chan error, 1)
	go func() { waited <- cmd.Wait() }()

	guardFired := false
	var waitErr error
	select {
	case waitErr = <-waited:
	case <-runCtx.Done():
		if ctx.Err() != nil {
			// The runner is stopping. The command is a process of the machine and
			// keeps running, as an exec of the session container does. The copy
			// goroutines end first: the deferred capture.Close removes the spool
			// they write to.
			outR.Close()
			errR.Close()
			copied.Wait()
			return protocol.ErrorResult(docker.ClassExecFailed, "the runner stopped while the command ran: "+ctx.Err().Error())
		}
		guardFired = true
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		waitErr = <-waited
	}
	// The pipes close when every holder has: a background process the command
	// started keeps them open past the command's end, so the read is cut.
	drained := make(chan struct{})
	go func() { copied.Wait(); close(drained) }()
	select {
	case <-drained:
	case <-time.After(drainGrace):
		outR.Close()
		errR.Close()
		<-drained
	}
	outR.Close()
	errR.Close()
	elapsed := time.Since(started)

	result := protocol.Result{Status: protocol.StatusOK}
	capture.Fill(ctx, b.uploading(), &result)
	code := exitCode(cmd.ProcessState, waitErr)
	if !guardFired {
		result.ExitCode = &code
	}
	if e := docker.TimeoutError(p, timeout, byDeadline, guardFired, !guardFired, code, elapsed); e != nil {
		result.Status = protocol.StatusError
		result.Error = e
	}
	return result
}

// exitCode is the command's exit code, or 128 plus the signal that ended it, as a
// shell reports it.
func exitCode(state *os.ProcessState, waitErr error) int {
	if state == nil {
		return -1
	}
	if ws, ok := state.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	if code := state.ExitCode(); code >= 0 {
		return code
	}
	var exitErr *exec.ExitError
	if errors.As(waitErr, &exitErr) {
		return exitErr.ExitCode()
	}
	return -1
}

// commandEnv is the environment of a command: the defaults of its user, the
// session's environment file, then the payload's variables. Nothing of the
// runner's own environment reaches it.
func (b *Backend) commandEnv(uid int, payload map[string]string) ([]string, error) {
	home, name := "/root", "root"
	if uid != 0 {
		home, name = "/home/"+hostmode.AgentUser, hostmode.AgentUser
	}
	vars := map[string]string{"PATH": DefaultPath, "HOME": home, "USER": name, "LOGNAME": name}
	file, err := ReadEnvFile(EnvFile(b.StateDir, b.Key))
	if err != nil {
		return nil, err
	}
	for k, v := range file {
		vars[k] = v
	}
	for k, v := range payload {
		vars[k] = v
	}
	out := make([]string, 0, len(vars))
	for k, v := range vars {
		out = append(out, k+"="+v)
	}
	sort.Strings(out)
	return out, nil
}

// ReadEnvFile reads the session's environment file. A missing file is no
// variables.
func ReadEnvFile(path string) (map[string]string, error) {
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	vars := map[string]string{}
	for _, entry := range bytes.Split(raw, []byte{0}) {
		k, v, ok := strings.Cut(string(entry), "=")
		if !ok || k == "" {
			continue
		}
		vars[k] = v
	}
	return vars, nil
}
