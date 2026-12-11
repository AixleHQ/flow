// Package host is the machine runner's second backend for the session ops: the
// `host` execution mode of a Coder workspace, where the agent's shell is a process
// of the machine and not of a session container, so there is no `docker exec` for
// it (docs/design/agent-runtimes/runner-host-mode.md §5.2). Backend runs `exec`, the
// file ops, `status` and `logs` as the agent user, `host.stop`, and the scrub and
// the reset by uid, label and path (§4.1).
//
// Everything that is not the machine's own, the compose stacks the agent started
// included, is found and removed by labels through the Docker API.
package host

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/hostmode"
	"github.com/aixlehq/aixle-runner/internal/protocol"
	"github.com/aixlehq/aixle-runner/internal/tunnel"
)

// RoleSupport is the `aixle.com/role` of the support container of a host session:
// the container that holds the session's services and its tmux server (§3.5). It
// is what the session ops find by label, as a container-mode runner finds its
// session container.
const RoleSupport = "host-support"

// LabelComposeProject is the label `docker compose` puts on what it creates.
const LabelComposeProject = "com.docker.compose.project"

// Result error classes the host backend adds to those of PROTOCOL.md §6.
const (
	// ClassForbiddenOwner: a `user`, `uid` or `gid` that is neither the agent user
	// nor root (§3.3).
	ClassForbiddenOwner = "forbidden_owner"
)

// StopTimeout is how long `host.stop` waits after SIGTERM before the daemon kills
// the support container, as `container.stop` does.
const StopTimeout = docker.StopTimeout

// DockerAPI is the part of the Docker SDK client the host backend calls.
// *client.Client implements it.
type DockerAPI interface {
	ContainerList(ctx context.Context, options client.ContainerListOptions) (client.ContainerListResult, error)
	ContainerInspect(ctx context.Context, containerID string, options client.ContainerInspectOptions) (client.ContainerInspectResult, error)
	ContainerStop(ctx context.Context, containerID string, options client.ContainerStopOptions) (client.ContainerStopResult, error)
	ContainerRemove(ctx context.Context, containerID string, options client.ContainerRemoveOptions) (client.ContainerRemoveResult, error)
	ExecCreate(ctx context.Context, containerID string, options client.ExecCreateOptions) (client.ExecCreateResult, error)
	ExecAttach(ctx context.Context, execID string, options client.ExecAttachOptions) (client.ExecAttachResult, error)
	ExecInspect(ctx context.Context, execID string, options client.ExecInspectOptions) (client.ExecInspectResult, error)
	VolumeList(ctx context.Context, options client.VolumeListOptions) (client.VolumeListResult, error)
	VolumeRemove(ctx context.Context, volumeID string, options client.VolumeRemoveOptions) (client.VolumeRemoveResult, error)
	NetworkList(ctx context.Context, options client.NetworkListOptions) (client.NetworkListResult, error)
	NetworkRemove(ctx context.Context, networkID string, options client.NetworkRemoveOptions) (client.NetworkRemoveResult, error)
}

// Backend is the host backend of one environment. The runner runs as root on the
// machine: the ops that act for the agent drop to its uid for the one process
// they start.
type Backend struct {
	API DockerAPI
	// Key is the environment's key, opaque as in docker.Environment.
	Key string
	// StateDir is the runner's state directory: the session directory and the
	// record of the agent's homes are in it, and nothing the agent can write.
	StateDir string
	// Logger receives what an op cannot put in its answer. Nil is slog.Default().
	Logger *slog.Logger
	// Uploader puts the output and the files over docker.OutputCap to the signed
	// URLs of an op's payload. Nil is docker.HTTPUploader{}.
	Uploader docker.Uploader
	// Now is replaced in tests.
	Now func() time.Time

	// The fields below are the machine's own and are replaced in tests; the zero
	// value of each is the real one.

	// Credential is the credential the agent's processes run with. Nil looks up
	// hostmode.AgentUser and its groups.
	Credential func() (*syscall.Credential, error)
	// Chown changes a file's owner without following a symlink. Nil is os.Lchown.
	Chown func(path string, uid, gid int) error
	// Processes lists and ends the processes of a uid. Nil reads /proc.
	Processes Processes
	// Tmux runs `tmux args…` in the support container and answers its output and
	// exit code. Nil goes through the daemon's exec API.
	Tmux func(ctx context.Context, containerID string, args ...string) (string, int, error)
	// Paths are the directories the scrub and the reset clean. The zero value is
	// the machine's own: DefaultPaths.
	Paths *Paths
	// AgentUID is the uid whose processes and files a scrub removes. Nil is
	// hostmode.AgentUID.
	AgentUID *int
	// KillTimeout bounds how long a scrub waits for the agent's processes to
	// end. Zero is 30 seconds.
	KillTimeout time.Duration

	// Proxy is the runner's callback-proxy relay: `host.start` opens the session's
	// listener on 127.0.0.1 through it, as `container.start` does with `network:
	// host`. Nil opens none.
	Proxy docker.ProxyHost
	// Tunnel is what the runner serves through the interactive tunnel. Nil when the
	// platform has not turned the tunnel on for this machine.
	Tunnel *tunnel.Serving

	// The fields below are what `host.start` touches on the machine; the zero value
	// of each is the machine's own.

	// KitRoot is where the kits are, one directory per image digest. Empty is
	// /opt/aixle/kits.
	KitRoot string
	// SudoersFile is the agent's sudoers drop-in. Empty is
	// /etc/sudoers.d/90-aixle-agent.
	SudoersFile string
	// MitmLog is the MITM log. Empty is MitmLogPath.
	MitmLog string
	// SystemBundles are the machine's CA bundles, the first that exists is used.
	// Nil is SystemBundles.
	SystemBundles []string
	// Run runs a command of the machine as root. Nil is os/exec.
	Run func(ctx context.Context, name string, args ...string) ([]byte, error)
	// LookPath finds a command of the machine. Nil is exec.LookPath.
	LookPath func(name string) (string, error)
	// ExecIn runs a command in the support container and answers its exit code and
	// output. Nil goes through the daemon's exec API.
	ExecIn func(ctx context.Context, containerID string, cmd ...string) (int, string, error)
	// Dialer reaches the session's ports. Nil is the machine's loopback.
	Dialer tunnel.Dialer
	// ReadyTimeout bounds how long `host.start` waits for the support container,
	// the CA and the ports. Zero is two minutes.
	ReadyTimeout time.Duration
	// PollInterval is the pause between two looks while it waits. Zero is 250 ms.
	PollInterval time.Duration
}

func (b *Backend) logger() *slog.Logger {
	if b.Logger == nil {
		return slog.Default()
	}
	return b.Logger
}

func (b *Backend) now() time.Time {
	if b.Now == nil {
		return time.Now()
	}
	return b.Now()
}

func (b *Backend) uploading() docker.Uploading {
	return docker.Uploading{Uploader: b.Uploader, Logger: b.logger(), Now: b.now}
}

func (b *Backend) paths() Paths {
	if b.Paths == nil {
		return DefaultPaths()
	}
	return *b.Paths
}

func (b *Backend) agentUID() int {
	if b.AgentUID == nil {
		return hostmode.AgentUID
	}
	return *b.AgentUID
}

func (b *Backend) chown(path string, uid, gid int) error {
	if b.Chown != nil {
		return b.Chown(path, uid, gid)
	}
	return os.Lchown(path, uid, gid)
}

var _ docker.SessionBackend = (*Backend)(nil)

// Handlers are the ops the runner of a host-mode machine runs: the session ops of
// both backends, `host.start`, `host.stop`, `env.scrub` and `env.reset`.
// `container.start` and `container.stop` have no handler here, so the loop answers
// them `unsupported_op`.
func (b *Backend) Handlers() map[string]docker.Handler {
	handlers := docker.SessionOps(b)
	handlers["host.start"] = docker.SessionOp(b.Start)
	handlers["host.stop"] = docker.SessionOp(b.Stop)
	handlers["env.scrub"] = docker.EnvironmentOp(b.Scrub)
	handlers["env.reset"] = docker.EnvironmentOp(b.Reset)
	return handlers
}

// SessionDir is where the runner keeps what belongs to the environment's session:
// the environment file, the mitm CA (§3.4). It is root's: the agent cannot write
// the state directory.
func SessionDir(stateDir, key string) string {
	return filepath.Join(stateDir, "host", key)
}

// EnvFile is the session's environment file in SessionDir: the variables of the
// agent's processes, as NAME=value entries each ended by a NUL byte, so a value
// can hold a newline. It is root-only, since it holds the session's secrets.
func EnvFile(stateDir, key string) string {
	return filepath.Join(SessionDir(stateDir, key), "env")
}

func (b *Backend) environmentFilter() client.Filters {
	return make(client.Filters).Add("label", docker.LabelEnvironment+"="+b.Key)
}

// supportContainer finds the environment's support container by its labels, as a
// restarted runner does: the container belongs to the daemon and nothing about it
// is kept in the runner's memory. Nil when the environment has none.
func (b *Backend) supportContainer(ctx context.Context) (*container.InspectResponse, error) {
	res, err := b.API.ContainerList(ctx, client.ContainerListOptions{All: true, Filters: b.environmentFilter().Add("label", docker.LabelSession)})
	if err != nil {
		return nil, err
	}
	for _, c := range res.Items {
		if c.Labels[docker.LabelEnvironment] != b.Key || c.Labels[docker.LabelSession] == "" || c.Labels[docker.LabelRole] != RoleSupport {
			continue
		}
		inspected, err := b.API.ContainerInspect(ctx, c.ID, client.ContainerInspectOptions{})
		if isNotFound(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		return &inspected.Container, nil
	}
	return nil, nil
}

// HoldsSession says whether the environment has a support container, running or
// not: the machine then holds a session and the runner does not update itself.
func (b *Backend) HoldsSession(ctx context.Context) (bool, error) {
	c, err := b.supportContainer(ctx)
	return c != nil, err
}

// requireSession is the support container a session op acts on. `running` asks for
// a running one, as `exec` needs; the file ops and `logs` work on one that has
// exited, so the platform can collect the output of an agent that ended. A
// container labelled with another session answers `session_mismatch`.
func (b *Backend) requireSession(ctx context.Context, sessionID int64, running bool) (*container.InspectResponse, *protocol.Result) {
	c, err := b.supportContainer(ctx)
	if err != nil {
		r := protocol.ErrorResult(docker.ClassDockerError, "finding the session's support container failed: "+err.Error())
		return nil, &r
	}
	if c == nil {
		r := protocol.ErrorResult(docker.ClassNoSessionContainer, fmt.Sprintf("environment %s has no support container: run host.start first", b.Key))
		return nil, &r
	}
	if r := checkSession(c, sessionID); r != nil {
		return nil, r
	}
	if running && (c.State == nil || !c.State.Running) {
		status := "unknown"
		if c.State != nil {
			status = string(c.State.Status)
		}
		r := protocol.ErrorResult(docker.ClassNoSessionContainer, fmt.Sprintf("the support container %s is not running (%s)", trimName(c.Name), status))
		return nil, &r
	}
	return c, nil
}

func checkSession(c *container.InspectResponse, id int64) *protocol.Result {
	var label string
	if c.Config != nil {
		label = c.Config.Labels[docker.LabelSession]
	}
	if label != strconv.FormatInt(id, 10) {
		r := protocol.ErrorResult(docker.ClassSessionMismatch, fmt.Sprintf(
			"the support container %s carries %s=%s, not the op's session %d; the op was not run", trimName(c.Name), docker.LabelSession, label, id))
		return &r
	}
	return nil
}

func trimName(name string) string { return strings.TrimPrefix(name, "/") }

// Stop is `host.stop`: it stops the session's support container, SIGTERM and
// SIGKILL StopTimeout seconds later, and removes it with its anonymous volumes. The
// agent's files stay, for the collection of its output that precedes a scrub
// (§5.2). Without a container of this session the op answers an error and touches
// nothing, as `container.stop` does.
func (b *Backend) Stop(ctx context.Context, sessionID int64, raw json.RawMessage) protocol.Result {
	if len(raw) > 0 && string(raw) != "null" {
		var p map[string]json.RawMessage
		if err := json.Unmarshal(raw, &p); err != nil {
			return protocol.ErrorResult(docker.ClassInvalidPayload, "the payload is not {}: "+err.Error())
		}
	}
	c, r := b.requireSession(ctx, sessionID, false)
	if r != nil {
		return *r
	}
	// The streams of the session end before its container goes (PROTOCOL.md §8.7).
	if b.Tunnel != nil {
		b.Tunnel.Clear(sessionID)
	}
	// The session's secrets go with its container (runner-host-mode.md §9, H1).
	// The agent's files stay. A failed removal is an error, so the op can be retried.
	if err := os.Remove(EnvFile(b.StateDir, b.Key)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return protocol.ErrorResult(docker.ClassDockerError, "removing the session's environment file failed: "+err.Error())
	}
	timeout := StopTimeout
	if _, err := b.API.ContainerStop(ctx, c.ID, client.ContainerStopOptions{Timeout: &timeout}); err != nil && !isNotFound(err) && !isNotModified(err) {
		return protocol.ErrorResult(docker.ClassDockerError, fmt.Sprintf("stopping %s failed: %v", trimName(c.Name), err))
	}
	// The removal runs under its own timeout: the op's context may have ended.
	removeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	_, err := b.API.ContainerRemove(removeCtx, c.ID, client.ContainerRemoveOptions{Force: true, RemoveVolumes: true})
	removed := true
	if isNotFound(err) {
		removed = false
	} else if err != nil {
		return protocol.ErrorResult(docker.ClassDockerError, fmt.Sprintf("removing %s failed: %v", trimName(c.Name), err))
	}
	// The listener goes after the container: the agent's last call has been
	// answered by then.
	b.closeProxy(sessionID)
	return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{"removed": removed}}
}

// summaryName is a container's name without its leading slash, or its id.
func summaryName(c container.Summary) string {
	if len(c.Names) > 0 {
		return trimName(c.Names[0])
	}
	return c.ID
}
