package host

import (
	"bytes"
	"context"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/moby/moby/api/pkg/stdcopy"
	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// TmuxSession is the tmux session of the agent's pane, the one the image's
// entrypoint creates.
const TmuxSession = "agent"

// TmuxTmpdir is where the support container's entrypoint puts the tmux socket
// (TMUX_TMPDIR in host-support.sh). A plain exec does not inherit it, so the
// runner's own tmux calls set it.
const TmuxTmpdir = "/dev/shm/tmux"

// RunStatus is `status`: the support container's state and the agent's pane. The
// container missing is `missing`; one that has not started, or whose tmux has no
// pane yet, is `starting`; one that has exited, or whose pane is dead (tmux's
// `remain-on-exit` keeps the pane of a CLI that ended, with its exit status), is
// `terminated` with that exit code; otherwise `running`. A container of another
// session is refused with `session_mismatch`.
func (b *Backend) RunStatus(ctx context.Context, sessionID int64) protocol.Result {
	c, err := b.supportContainer(ctx)
	if err != nil {
		return protocol.ErrorResult(docker.ClassDockerError, "finding the session's support container failed: "+err.Error())
	}
	if c == nil {
		return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{"state": docker.StateMissing}}
	}
	if r := checkSession(c, sessionID); r != nil {
		return *r
	}
	data := map[string]any{"container_id": c.ID, "name": trimName(c.Name)}
	state := c.State
	if state == nil {
		state = &container.State{}
	}
	switch {
	case state.Running:
		return b.paneStatus(ctx, c, data)
	case state.Status == container.StateCreated || state.Status == container.StateRestarting:
		data["state"] = docker.StateStarting
	case state.Status == container.StateExited || state.Status == container.StateDead || state.Status == container.StateRemoving:
		data["state"] = docker.StateTerminated
		data["exit_code"] = state.ExitCode
		data["oom_killed"] = state.OOMKilled
	default:
		return protocol.ErrorResult(docker.ClassDockerError, fmt.Sprintf("the support container is in a state the runner does not know: %q", state.Status))
	}
	return protocol.Result{Status: protocol.StatusOK, Data: data}
}

func (b *Backend) paneStatus(ctx context.Context, c *container.InspectResponse, data map[string]any) protocol.Result {
	out, code, err := b.tmux(ctx, c.ID, "list-panes", "-t", TmuxSession, "-F", "#{pane_dead} #{pane_dead_status}")
	switch {
	case ctx.Err() != nil:
		return protocol.ErrorResult(docker.ClassDockerError, "the runner stopped while it asked tmux: "+ctx.Err().Error())
	case err != nil:
		return protocol.ErrorResult(docker.ClassDockerError, "asking the support container's tmux failed: "+err.Error())
	case code != 0:
		// The tmux server has no session of the agent yet.
		data["state"] = docker.StateStarting
		return protocol.Result{Status: protocol.StatusOK, Data: data}
	}
	dead, status, _ := strings.Cut(strings.TrimSpace(firstLine(out)), " ")
	if dead != "1" {
		data["state"] = docker.StateRunning
		return protocol.Result{Status: protocol.StatusOK, Data: data}
	}
	exit, err := strconv.Atoi(strings.TrimSpace(status))
	if err != nil {
		exit = -1
	}
	data["state"] = docker.StateTerminated
	data["exit_code"] = exit
	data["oom_killed"] = false
	return protocol.Result{Status: protocol.StatusOK, Data: data}
}

func firstLine(s string) string {
	line, _, _ := strings.Cut(s, "\n")
	return line
}

// tmux runs a tmux command in the support container, where the agent's server is.
func (b *Backend) tmux(ctx context.Context, containerID string, args ...string) (string, int, error) {
	if b.Tmux != nil {
		return b.Tmux(ctx, containerID, args...)
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	created, err := b.API.ExecCreate(ctx, containerID, client.ExecCreateOptions{
		Cmd: append([]string{"tmux"}, args...), AttachStdout: true, AttachStderr: true,
		Env: []string{"TMUX_TMPDIR=" + TmuxTmpdir},
	})
	if err != nil {
		return "", 0, err
	}
	attached, err := b.API.ExecAttach(ctx, created.ID, client.ExecAttachOptions{})
	if err != nil {
		return "", 0, err
	}
	defer attached.Close()
	stop := context.AfterFunc(ctx, attached.Close)
	defer stop()
	var stdout, stderr bytes.Buffer
	if _, err := stdcopy.StdCopy(&stdout, &stderr, attached.Reader); err != nil && ctx.Err() == nil {
		return "", 0, err
	}
	for range 50 {
		inspected, err := b.API.ExecInspect(ctx, created.ID, client.ExecInspectOptions{})
		if err != nil {
			return "", 0, err
		}
		if !inspected.Running {
			return stdout.String(), inspected.ExitCode, nil
		}
		select {
		case <-ctx.Done():
			return "", 0, ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
	}
	return "", 0, fmt.Errorf("tmux did not end")
}
