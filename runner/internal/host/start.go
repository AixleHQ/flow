package host

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/moby/moby/api/pkg/stdcopy"
	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/fsutil"
	"github.com/aixlehq/aixle-runner/internal/hostmode"
	"github.com/aixlehq/aixle-runner/internal/protocol"
	"github.com/aixlehq/aixle-runner/internal/tunnel"
)

// `host.start` (docs/design/agent-runtimes/runner-host-mode.md §3.5, steps 1 to 5;
// §11.3 D-20b-1 to D-20b-6, D-20b-8, D-20b-9): the image, the kit, the environment
// file, the support container, the trust stores, the agent's pane. Its handoff with
// the support container is three things: the CA certificate the container's
// mitmdump writes into the session directory, the ports every service listens on
// at 127.0.0.1, and the pane log the container writes through the machine's root.

// Result error classes of `host.start` (PROTOCOL.md §6.6).
const (
	// ClassHostNotReady: the machine is not installed for host sessions (no agent
	// user, no /workspace).
	ClassHostNotReady = "host_not_ready"
	// ClassHomeTaken: the runtime's HOME exists and is another user's.
	ClassHomeTaken = "home_taken"
	// ClassAgentSudoUnavailable: `agent_sudo` asked for and the machine has no sudo.
	ClassAgentSudoUnavailable = "agent_sudo_unavailable"
	// ClassKitFailed: the kit could not be placed.
	ClassKitFailed = "kit_failed"
	// ClassSupportContainerUnusable: the support container did not start, did not
	// get ready, or cannot enter the machine's namespaces.
	ClassSupportContainerUnusable = "support_container_unusable"
	// ClassMitmNotReady: the support container's mitmdump wrote no CA certificate, or its port never accepted a connection.
	ClassMitmNotReady = "mitm_not_ready"
)

// RoleKit is the `aixle.com/role` of the one-shot container that places the kit
// and prints the session's MITM variables.
const RoleKit = "host-kit"

// The support container's side of the handoff.
const (
	// HostRootTarget is where the machine's root is mounted in the support container.
	HostRootTarget = "/host"
	// SupportScript is the image's script the support container runs: the services
	// part of the entrypoint (docker/base/host/host-support.sh).
	SupportScript = "/opt/aixle/host-support.sh"
	// KitScript is the image's script that places the kit (docker/base/host/kit-build.sh).
	KitScript = "/opt/aixle/kit-build.sh"
	// MitmEnvScript holds the variable list a process needs to go through the proxy
	// (docker/base/logger/mitm-env.sh), shared with the agent container.
	MitmEnvScript = "/opt/mitm/mitm-env.sh"
	// PaneShell is the shell of the panes and of the IDE's terminal: it enters the
	// machine's namespaces as the agent (D-20b-2).
	PaneShell = "/opt/aixle/host-bin/host-shell"
	// ReadyLine is what the support container's script prints once its services run,
	// as an agent container's entrypoint does.
	ReadyLine = "Container ready."
	// CACertificate is the public certificate mitmdump writes into its directory.
	CACertificate = "mitmproxy-ca-cert.pem"
	// CombinedBundle is the system bundle and the CA, for OpenSSL, curl, git, Python.
	CombinedBundle = "combined-ca-bundle.pem"
	// mitmTarget is where the CA directory is mounted in the support container: root's
	// `~/.mitmproxy`, since the container runs as root (D-20b-1).
	mitmTarget = "/root/.mitmproxy"
)

// SupportCapabilities are added to Docker's default set for `nsenter` and for sudo in
// the panes (D-20b-1). Not `--privileged`.
var SupportCapabilities = []string{"SYS_ADMIN", "SYS_PTRACE"}

// SystemBundles are the machine's CA bundles, the first that exists is used (§3.4).
var SystemBundles = []string{"/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt"}

// StartPayload is the payload of `host.start`. The session is the envelope's.
type StartPayload struct {
	// Image is the agent image: the support container's and the kit's source.
	Image string `json:"image"`
	// CLIVersion is the registry's pin of the runtime's CLI. A kit whose image
	// reports another version is logged and reported, not refused (§3.2).
	CLIVersion string `json:"cli_version"`
	// Env is the session's environment, as `container.start` gets it.
	Env map[string]string `json:"env"`
	// Home is the runtime's HOME (`/home/claude`, …), the agent's on the machine.
	Home string `json:"home"`
	// MitmPort is the support container's mitmdump port on 127.0.0.1.
	MitmPort int `json:"mitm_port"`
	// ProxyPort is the runner's callback-proxy listener on 127.0.0.1.
	ProxyPort int `json:"proxy_port"`
	// Tunnel is the five ports of the session's services, as `container.start`'s.
	Tunnel *docker.TunnelPayload `json:"tunnel"`
	// AgentSudo installs the sudoers drop-in of the agent; false removes it (§3.1).
	AgentSudo bool `json:"agent_sudo"`
}

// tunnelEnv are the variables the image's script reads the five ports from, in the
// order of docker.TunnelSurfaces.
var tunnelEnv = []string{"TTYD_PORT", "VIEW_PORT", "WATCHER_PORT", "UPLOAD_PORT", "VSCODE_PORT"}

// paneCommand is the variable the strategy puts the CLI's command in. The support
// container does not get it: the runner sends it once trust is installed (step 5).
const paneCommand = "TTYD_CMD"

type startPlan struct {
	sessionID int64
	payload   StartPayload
	ref       string
	ports     []int
	name      string
}

// SupportName is the session's support container, `aixle-<key>-<session id>-support`.
func (b *Backend) SupportName(sessionID int64) string {
	return fmt.Sprintf("aixle-%s-%d-support", b.Key, sessionID)
}

// StartAPI is what `host.start` calls of the daemon beyond the session ops.
// *client.Client implements it.
type StartAPI interface {
	DockerAPI
	docker.ImageAPI
	ContainerCreate(ctx context.Context, options client.ContainerCreateOptions) (client.ContainerCreateResult, error)
	ContainerStart(ctx context.Context, containerID string, options client.ContainerStartOptions) (client.ContainerStartResult, error)
	ContainerWait(ctx context.Context, containerID string, options client.ContainerWaitOptions) client.ContainerWaitResult
	ContainerLogs(ctx context.Context, containerID string, options client.ContainerLogsOptions) (client.ContainerLogsResult, error)
}

func invalid(format string, args ...any) protocol.Result {
	return protocol.ErrorResult(docker.ClassInvalidPayload, fmt.Sprintf(format, args...))
}

// optionalFields are the payload's fields that may be absent. Absent means the
// default; an explicit JSON null is none of their types and is refused.
var optionalFields = []string{"env", "cli_version", "agent_sudo"}

var envName = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func (b *Backend) plan(sessionID int64, raw json.RawMessage) (*startPlan, *protocol.Result) {
	fail := func(r protocol.Result) (*startPlan, *protocol.Result) { return nil, &r }
	var p StartPayload
	if err := json.Unmarshal(raw, &p); err != nil {
		return fail(invalid("the payload is not a host.start payload: %v", err))
	}
	if field := docker.NullIn(raw, optionalFields...); field != "" {
		return fail(invalid("`%s` is null: omit it, or send its own type", field))
	}
	ref, err := docker.ImageReference(p.Image)
	if err != nil {
		return fail(invalid("%s", err.Error()))
	}
	for name, value := range p.Env {
		if !envName.MatchString(name) {
			return fail(invalid("`env` has an invalid variable name %q", name))
		}
		if strings.ContainsRune(value, 0) {
			return fail(invalid("`env.%s` holds a NUL byte", name))
		}
	}
	if !safeHome(p.Home) {
		return fail(invalid("`home` must be an absolute, clean path below a directory of /, got %q", p.Home))
	}
	if p.Tunnel == nil {
		return fail(invalid("`tunnel` is required: the session's services listen on its ports"))
	}
	if len(p.Tunnel.Ports) != len(docker.TunnelSurfaces) {
		return fail(invalid("`tunnel.ports` must have exactly the keys %s", strings.Join(docker.TunnelSurfaces, ", ")))
	}
	ports := make([]int, 0, len(docker.TunnelSurfaces)+2)
	for _, surface := range docker.TunnelSurfaces {
		port, ok := p.Tunnel.Ports[surface]
		if !ok {
			return fail(invalid("`tunnel.ports` must have exactly the keys %s", strings.Join(docker.TunnelSurfaces, ", ")))
		}
		ports = append(ports, port)
	}
	named := map[string]int{"mitm_port": p.MitmPort, "proxy_port": p.ProxyPort}
	for _, field := range []string{"mitm_port", "proxy_port"} {
		ports = append(ports, named[field])
	}
	seen := map[int]bool{}
	for _, port := range ports {
		if port < docker.MinProxyPort || port > docker.MaxProxyPort {
			return fail(invalid("every port of `tunnel.ports`, `mitm_port` and `proxy_port` must be an integer from %d to %d, got %d", docker.MinProxyPort, docker.MaxProxyPort, port))
		}
		if seen[port] {
			return fail(invalid("`tunnel.ports`, `mitm_port` and `proxy_port` must be seven different ports, %d is named twice", port))
		}
		seen[port] = true
	}
	return &startPlan{sessionID: sessionID, payload: p, ref: ref, ports: ports[:len(docker.TunnelSurfaces)], name: b.SupportName(sessionID)}, nil
}

// Start is `host.start`. It returns once the agent's pane has its command, or with
// an error and nothing of the session left running: a support container that was
// made is removed, and the proxy listener closed. The files it wrote stay for the
// scrub, as a failed `container.start` leaves its volumes.
func (b *Backend) Start(ctx context.Context, sessionID int64, raw json.RawMessage) protocol.Result {
	if deadline, ok := protocol.OpDeadline(ctx); ok {
		var cancel context.CancelFunc
		ctx, cancel = context.WithDeadline(ctx, deadline)
		defer cancel()
	}
	plan, r := b.plan(sessionID, raw)
	if r != nil {
		return *r
	}
	api, ok := b.API.(StartAPI)
	if !ok {
		return protocol.ErrorResult(docker.ClassDockerError, "the runner's Docker client cannot create containers")
	}

	// 1. Preflight: nothing is made for a session that cannot start here.
	if r := b.preflightStart(ctx, plan); r != nil {
		return *r
	}

	// 2. The image, the kit, the files.
	if err := docker.Pull(ctx, api, plan.ref); err != nil {
		if r := pastDeadline(ctx, "the pull of "+plan.ref); r != nil {
			return *r
		}
		return protocol.ErrorResult(docker.ClassImagePull, fmt.Sprintf("pulling %s failed: %v", plan.ref, err))
	}
	inspected, err := api.ImageInspect(ctx, plan.ref)
	if err != nil {
		return protocol.ErrorResult(docker.ClassImagePull, fmt.Sprintf("inspecting %s failed: %v", plan.ref, err))
	}
	kit := filepath.Join(b.kitRoot(), kitName(inspected.ID))
	if r := b.prepareHome(plan.payload.Home); r != nil {
		return *r
	}
	if r := b.prepareWorkspace(); r != nil {
		return *r
	}
	if r := b.setAgentSudo(ctx, plan.payload.AgentSudo); r != nil {
		return *r
	}
	sessionDir := SessionDir(b.StateDir, b.Key)
	caDir := filepath.Join(sessionDir, "mitm")
	if err := os.MkdirAll(caDir, 0o700); err != nil {
		return b.fsFailed("making the CA directory", err)
	}
	if err := os.Chmod(sessionDir, 0o700); err != nil {
		return b.fsFailed("making the session directory root's", err)
	}
	if err := os.Chmod(caDir, 0o700); err != nil {
		return b.fsFailed("making the CA directory root's", err)
	}
	if err := b.prepareMitmLog(); err != nil {
		return b.fsFailed("preparing the MITM log", err)
	}
	trustDir := filepath.Join(plan.payload.Home, ".mitmproxy")
	bundle := b.systemBundle()
	combined := ""
	if bundle != "" {
		combined = filepath.Join(trustDir, CombinedBundle)
	}
	prepared, r := b.placeKit(ctx, api, plan, kit, filepath.Join(trustDir, CACertificate), combined, bundle)
	if r != nil {
		return *r
	}
	if err := b.linkHomePieces(kit, plan.payload.Home); err != nil {
		return protocol.ErrorResult(ClassKitFailed, fmt.Sprintf("linking the kit into the home %s failed: %v", plan.payload.Home, err))
	}
	prepared.imageEnv = imageEnv(inspected)
	if note := cliVersionNote(plan.payload.CLIVersion, prepared.cliVersion); note != "" {
		b.logger().Warn(note, "environment", b.Key, "session", sessionID)
	}
	if err := WriteEnvFile(EnvFile(b.StateDir, b.Key), b.sessionEnv(plan, kit, prepared)); err != nil {
		return b.fsFailed("writing the session's environment file", err)
	}

	// 3. The support container, with the proxy listener it calls.
	if b.Proxy != nil {
		if r := b.openListener(sessionID, plan.payload.ProxyPort); r != nil {
			return *r
		}
	}
	id, r := b.startSupport(ctx, api, plan, caDir)
	if r != nil {
		b.closeProxy(sessionID)
		return *r
	}
	abandon := func(r protocol.Result) protocol.Result {
		b.abandonSupport(ctx, sessionID, id)
		return r
	}

	// 4. Ready, the CA, the namespaces, the trust stores.
	if r := b.waitReady(ctx, api, id, filepath.Join(caDir, CACertificate)); r != nil {
		return abandon(*r)
	}
	if r := b.waitMitmPort(ctx, plan.payload.MitmPort); r != nil {
		return abandon(*r)
	}
	if r := b.checkNamespaces(ctx, api, id); r != nil {
		return abandon(*r)
	}
	if r := b.installTrust(ctx, plan.payload.Home, filepath.Join(caDir, CACertificate), bundle, kit); r != nil {
		return abandon(*r)
	}
	if b.Tunnel != nil {
		if r := b.serveTunnel(ctx, api, sessionID, id, plan.ports); r != nil {
			return abandon(*r)
		}
	}

	// 5. The agent's pane.
	if cmd := plan.payload.Env[paneCommand]; cmd != "" && cmd != "bash" {
		if _, code, err := b.tmux(ctx, id, "send-keys", "-t", TmuxSession, cmd, "Enter"); err != nil || code != 0 {
			return abandon(protocol.ErrorResult(ClassSupportContainerUnusable, fmt.Sprintf("sending the CLI's command to the pane failed (exit %d): %v", code, err)))
		}
	}

	data := map[string]any{"container_id": id, "name": plan.name, "kit": kit}
	if prepared.cliVersion != "" {
		data["image_cli_version"] = prepared.cliVersion
	}
	return protocol.Result{Status: protocol.StatusOK, Data: data}
}

func (b *Backend) fsFailed(step string, err error) protocol.Result {
	return protocol.ErrorResult(ClassHostNotReady, fmt.Sprintf("%s failed: %v", step, err))
}

func pastDeadline(ctx context.Context, step string) *protocol.Result {
	if !errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return nil
	}
	r := protocol.ErrorResult(docker.ClassContainerStartFailed, fmt.Sprintf(
		"the op's deadline_at passed during %s; nobody waits for this result, so nothing was started", step))
	return &r
}

// kitName is the kit's directory: the image's digest, 12 hex digits (§3.2).
func kitName(imageID string) string {
	digest := strings.TrimPrefix(imageID, "sha256:")
	if len(digest) > 12 {
		digest = digest[:12]
	}
	return digest
}

func (b *Backend) kitRoot() string {
	if b.KitRoot == "" {
		return filepath.Join(hostmode.OptDir, "kits")
	}
	return b.KitRoot
}

func (b *Backend) sudoersFile() string {
	if b.SudoersFile == "" {
		return "/etc/sudoers.d/90-aixle-agent"
	}
	return b.SudoersFile
}

// MitmLogPath is the MITM log on the machine, at the adapters' path
// (`Agents::BaseAdapter::MITM_LOG_PATH`), mounted into the support container (D-20b-3).
const MitmLogPath = hostmode.MitmDir + "/http.log"

func (b *Backend) mitmLog() string {
	if b.MitmLog == "" {
		return MitmLogPath
	}
	return b.MitmLog
}

func fileOwner(info fs.FileInfo) (int, bool) {
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, false
	}
	return int(st.Uid), true
}

func isAddrInUse(err error) bool { return errors.Is(err, syscall.EADDRINUSE) }

func (b *Backend) lookPath(name string) (string, error) {
	if b.LookPath != nil {
		return b.LookPath(name)
	}
	return exec.LookPath(name)
}

// run runs a command of the machine as root, the runner's own user.
func (b *Backend) run(ctx context.Context, name string, args ...string) ([]byte, error) {
	if b.Run != nil {
		return b.Run(ctx, name, args...)
	}
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = []string{"PATH=" + DefaultPath}
	return cmd.CombinedOutput()
}

func (b *Backend) workspace() string { return b.paths().Workspace }

func (b *Backend) preflightStart(ctx context.Context, plan *startPlan) *protocol.Result {
	fail := func(r protocol.Result) *protocol.Result { return &r }
	c, err := b.supportContainer(ctx)
	if err != nil {
		return fail(protocol.ErrorResult(docker.ClassDockerError, "finding the session's support container failed: "+err.Error()))
	}
	if c != nil {
		if r := checkSession(c, plan.sessionID); r != nil {
			return r
		}
		return fail(protocol.ErrorResult(docker.ClassContainerExists, fmt.Sprintf(
			"environment %s already has the support container %s: run host.stop or env.scrub first", b.Key, trimName(c.Name))))
	}
	if _, err := b.credential(hostmode.AgentUID, hostmode.AgentGID); err != nil {
		return fail(protocol.ErrorResult(ClassHostNotReady, fmt.Sprintf("the machine is not installed for host sessions: %v", err)))
	}
	if info, err := os.Stat(b.workspace()); err != nil || !info.IsDir() {
		return fail(protocol.ErrorResult(ClassHostNotReady, fmt.Sprintf("the machine is not installed for host sessions: %s is not a directory", b.workspace())))
	}
	if busy := portsInUse(append(append([]int{}, plan.ports...), plan.payload.MitmPort)); len(busy) > 0 {
		return fail(protocol.ErrorResult(docker.ClassPortsInUse, fmt.Sprintf(
			"the session's ports %s are in use on this machine, so the session cannot start here. Nothing was created", joinPorts(busy))))
	}
	return nil
}

// portsInUse are the ports that cannot be bound on the machine's loopback now.
func portsInUse(ports []int) []int {
	var busy []int
	for _, port := range ports {
		l, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
		if err != nil {
			busy = append(busy, port)
			continue
		}
		l.Close()
	}
	return busy
}

func joinPorts(ports []int) string {
	parts := make([]string, len(ports))
	for i, p := range ports {
		parts[i] = strconv.Itoa(p)
	}
	return strings.Join(parts, ", ")
}

// prepareHome makes the runtime's HOME the agent's, records it for the scrub, and
// refuses one that is another user's (§3.3).
func (b *Backend) prepareHome(home string) *protocol.Result {
	fail := func(r protocol.Result) *protocol.Result { return &r }
	info, err := os.Lstat(home)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		if err := os.MkdirAll(home, 0o755); err != nil {
			return fail(b.fsFailed("making the home "+home, err))
		}
		if err := b.chown(home, b.agentUID(), hostmode.AgentGID); err != nil {
			return fail(b.fsFailed("giving the home "+home+" to the agent", err))
		}
	case err != nil:
		return fail(b.fsFailed("reading the home "+home, err))
	case !info.IsDir():
		return fail(protocol.ErrorResult(ClassHomeTaken, fmt.Sprintf("the home %s exists and is not a directory", home)))
	default:
		if owner, ok := fileOwner(info); ok && owner != b.agentUID() {
			return fail(protocol.ErrorResult(ClassHomeTaken, fmt.Sprintf("the home %s exists and belongs to uid %d, not to the agent (uid %d)", home, owner, b.agentUID())))
		}
	}
	if err := RecordHome(b.StateDir, home); err != nil {
		return fail(b.fsFailed("recording the home", err))
	}
	trust := filepath.Join(home, ".mitmproxy")
	if err := os.MkdirAll(trust, 0o755); err != nil {
		return fail(b.fsFailed("making "+trust, err))
	}
	if err := b.chown(trust, b.agentUID(), hostmode.AgentGID); err != nil {
		return fail(b.fsFailed("giving "+trust+" to the agent", err))
	}
	return nil
}

// prepareWorkspace makes /workspace/repo and /workspace/outputs the agent's, as the
// image's entrypoint does in a container. A new or reset machine has neither, and the
// session context tells the agent to write its results to outputs.
func (b *Backend) prepareWorkspace() *protocol.Result {
	for _, name := range []string{"repo", "outputs"} {
		dir := filepath.Join(b.workspace(), name)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			r := b.fsFailed("making "+dir, err)
			return &r
		}
		if err := b.chown(dir, b.agentUID(), hostmode.AgentGID); err != nil {
			r := b.fsFailed("giving "+dir+" to the agent", err)
			return &r
		}
	}
	return nil
}

// setAgentSudo installs or removes the agent's sudoers drop-in (§3.1, D-20b-11): a
// temporary file checked by `visudo -cf`, then renamed into place.
func (b *Backend) setAgentSudo(ctx context.Context, on bool) *protocol.Result {
	fail := func(r protocol.Result) *protocol.Result { return &r }
	path := b.sudoersFile()
	if !on {
		if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return fail(b.fsFailed("removing the agent's sudoers drop-in", err))
		}
		return nil
	}
	if _, err := b.lookPath("sudo"); err != nil {
		return fail(protocol.ErrorResult(ClassAgentSudoUnavailable, "agent_sudo is on, and this machine has no sudo"))
	}
	tmp := path + ".tmp"
	line := hostmode.AgentUser + " ALL=(ALL) NOPASSWD: ALL\n"
	if err := os.WriteFile(tmp, []byte(line), 0o440); err != nil {
		return fail(b.fsFailed("writing the agent's sudoers drop-in", err))
	}
	if out, err := b.run(ctx, "visudo", "-cf", tmp); err != nil {
		os.Remove(tmp)
		return fail(b.fsFailed("checking the agent's sudoers drop-in", fmt.Errorf("%v: %s", err, strings.TrimSpace(string(out)))))
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
		return fail(b.fsFailed("installing the agent's sudoers drop-in", err))
	}
	return nil
}

// prepareMitmLog creates the MITM log before the container starts, as D-20b-9 says:
// root's, group the agent's, 0664, so the CLI's HTTP/2 logger on the machine and the
// container's mitmdump append to one file.
func (b *Backend) prepareMitmLog() error {
	path := b.mitmLog()
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o664)
	if err != nil {
		return err
	}
	f.Close()
	if err := b.chown(path, 0, hostmode.AgentGID); err != nil {
		return err
	}
	return os.Chmod(path, 0o664)
}

func (b *Backend) systemBundle() string {
	bundles := b.SystemBundles
	if bundles == nil {
		bundles = SystemBundles
	}
	for _, path := range bundles {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path
		}
	}
	return ""
}

// prepared is what the one-shot container of the image reports: the MITM variables
// and the version of its CLI.
type prepared struct {
	vars       []string
	cliVersion string
	// imageEnv is the image's own environment (`ENV` of its Dockerfile), which an
	// agent container has and a process of the machine would not: COPILOT_HOME,
	// COPILOT_AUTO_UPDATE and the like.
	imageEnv []string
}

// imageEnv is the image's `ENV`, without what is the container's own: its PATH,
// HOME and HOSTNAME.
func imageEnv(inspected client.ImageInspectResult) []string {
	if inspected.Config == nil {
		return nil
	}
	var out []string
	for _, entry := range inspected.Config.Env {
		name, _, ok := strings.Cut(entry, "=")
		if !ok || name == "PATH" || name == "HOME" || name == "HOSTNAME" {
			continue
		}
		out = append(out, entry)
	}
	return out
}

// linkHomePieces links what the kit copied from under the runtime's HOME into the
// agent's home on the machine, where the CLI looks for it (Copilot's package cache,
// for one). An entry that is already there is left as it is. The links go with the
// home's contents at a scrub, and host.start makes them again.
func (b *Backend) linkHomePieces(kit, home string) error {
	raw, err := os.ReadFile(filepath.Join(kit, "kit.copied"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, line := range strings.Split(string(raw), "\n") {
		path := strings.TrimSpace(line)
		rel, ok := strings.CutPrefix(path, home+"/")
		if !ok || rel == "" || filepath.Clean(path) != path {
			continue
		}
		if _, err := os.Lstat(path); err == nil {
			continue
		}
		dir := home
		for _, part := range strings.Split(filepath.Dir(rel), "/") {
			if part == "." {
				break
			}
			dir = filepath.Join(dir, part)
			if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
				return err
			}
			if err := b.chown(dir, b.agentUID(), hostmode.AgentGID); err != nil {
				return err
			}
		}
		if err := os.Symlink(filepath.Join(kit, path), path); err != nil {
			return err
		}
		if err := b.chown(path, b.agentUID(), hostmode.AgentGID); err != nil {
			return err
		}
	}
	return nil
}

// placeKit runs the image once with the machine's root at /host (D-20b-5): it places
// the kit when the digest has none, and prints the session's MITM variables with the
// machine's paths (mitm-env.sh, the list the agent container uses) and the image's
// CLI version.
func (b *Backend) placeKit(ctx context.Context, api StartAPI, plan *startPlan, kit, caPEM, combined, bundle string) (prepared, *protocol.Result) {
	fail := func(class, format string, args ...any) (prepared, *protocol.Result) {
		r := protocol.ErrorResult(class, fmt.Sprintf(format, args...))
		return prepared{}, &r
	}
	script := strings.Join([]string{
		"set -e",
		fmt.Sprintf("%s %s >&2", KitScript, shellQuote(HostRootTarget+kit)),
		"source " + MitmEnvScript,
		fmt.Sprintf("mitm_env_vars %s %s %s 127.0.0.1 %d %s | sed 's/^/env /'",
			shellQuote(caPEM), shellQuote(combined), shellQuote(bundle), plan.payload.MitmPort, shellQuote(filepath.Join(kit, "host-bin", "http2-logger.js"))),
		"printf 'cli_version %s\\n' \"$(head -n1 /etc/aixle-cli-version 2>/dev/null)\"",
	}, "\n")
	var env []string
	for _, name := range []string{"MITM_LOG_PATH", "MITM_LOG_MAX_BODY", "MITM_TRACKED_DOMAINS", "NODE_OPTIONS"} {
		if value, ok := plan.payload.Env[name]; ok {
			env = append(env, name+"="+value)
		}
	}
	kitContainer := fmt.Sprintf("aixle-%s-%d-kit", b.Key, plan.sessionID)
	created, err := api.ContainerCreate(ctx, client.ContainerCreateOptions{
		Name: kitContainer,
		Config: &container.Config{
			Image: plan.ref, User: "0", Env: env,
			Entrypoint: []string{"bash", "-c", script},
			Labels: map[string]string{
				docker.LabelEnvironment: b.Key,
				docker.LabelRole:        RoleKit,
			},
		},
		HostConfig: &container.HostConfig{
			Binds:       []string{"/:" + HostRootTarget},
			NetworkMode: "none",
		},
		Platform: docker.ImagePlatform(ctx, api, plan.ref),
	})
	if err != nil {
		if ctx.Err() != nil {
			// The daemon may have made the container before the answer was cut.
			b.removeQuietly(ctx, api, kitContainer)
		}
		return fail(ClassKitFailed, "creating the kit's container failed: %v", err)
	}
	defer b.removeQuietly(ctx, api, created.ID)
	if _, err := api.ContainerStart(ctx, created.ID, client.ContainerStartOptions{}); err != nil {
		return fail(ClassKitFailed, "starting the kit's container failed: %v", err)
	}
	waited := api.ContainerWait(ctx, created.ID, client.ContainerWaitOptions{Condition: container.WaitConditionNotRunning})
	var code int64
	select {
	case res := <-waited.Result:
		code = res.StatusCode
	case err := <-waited.Error:
		if r := pastDeadline(ctx, "placing the kit"); r != nil {
			return prepared{}, r
		}
		return fail(ClassKitFailed, "waiting for the kit's container failed: %v", err)
	}
	stdout, stderr, err := b.containerOutput(ctx, api, created.ID)
	if err != nil {
		return fail(ClassKitFailed, "reading the kit's container output failed: %v", err)
	}
	if code != 0 {
		return fail(ClassKitFailed, "placing the kit %s failed (exit %d): %s", kit, code, tail(stderr, 2000))
	}
	var out prepared
	for _, line := range strings.Split(stdout, "\n") {
		if v, ok := strings.CutPrefix(line, "env "); ok && strings.Contains(v, "=") {
			out.vars = append(out.vars, v)
		} else if v, ok := strings.CutPrefix(line, "cli_version "); ok {
			out.cliVersion = strings.TrimSpace(v)
		}
	}
	if len(out.vars) == 0 {
		return fail(ClassKitFailed, "the image printed no MITM variables: is %s in it?", MitmEnvScript)
	}
	return out, nil
}

func (b *Backend) removeQuietly(ctx context.Context, api StartAPI, id string) {
	removeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
	defer cancel()
	if _, err := api.ContainerRemove(removeCtx, id, client.ContainerRemoveOptions{Force: true, RemoveVolumes: true}); err != nil && !isNotFound(err) {
		b.logger().Warn("removing a container of host.start failed; env.scrub removes it", "environment", b.Key, "container", id, "error", err)
	}
}

func (b *Backend) containerOutput(ctx context.Context, api StartAPI, id string) (string, string, error) {
	logs, err := api.ContainerLogs(ctx, id, client.ContainerLogsOptions{ShowStdout: true, ShowStderr: true})
	if err != nil {
		return "", "", err
	}
	defer logs.Close()
	var stdout, stderr bytes.Buffer
	if _, err := stdcopy.StdCopy(&stdout, &stderr, io.LimitReader(logs, docker.OutputCap)); err != nil {
		return "", "", err
	}
	return stdout.String(), stderr.String(), nil
}

func tail(s string, n int) string {
	s = strings.TrimSpace(s)
	if len(s) > n {
		return "…" + s[len(s)-n:]
	}
	return s
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// cliVersionNote is the line logged when the image's CLI is not the registry's pin.
func cliVersionNote(pin, image string) string {
	if pin == "" || image == "" || strings.Contains(image, pin) {
		return ""
	}
	return fmt.Sprintf("the image's CLI reports %q, not the registry's pin %q; the session starts with the image's", image, pin)
}

// sessionEnv is the agent's environment on the machine: the image's, the session's, then the
// MITM variables with the machine's paths, the home, the kit's PATH, the session's
// compose project and its support container.
func (b *Backend) sessionEnv(plan *startPlan, kit string, prep prepared) map[string]string {
	vars := map[string]string{}
	for _, entry := range prep.imageEnv {
		k, v, _ := strings.Cut(entry, "=")
		vars[k] = v
	}
	for k, v := range plan.payload.Env {
		vars[k] = v
	}
	delete(vars, paneCommand)
	for _, entry := range prep.vars {
		k, v, _ := strings.Cut(entry, "=")
		vars[k] = v
	}
	path := []string{filepath.Join(kit, "host-bin")}
	if raw, err := os.ReadFile(filepath.Join(kit, "kit.path")); err == nil {
		for _, dir := range strings.Split(string(raw), "\n") {
			if dir = strings.TrimSpace(dir); filepath.IsAbs(dir) {
				path = append(path, filepath.Join(kit, dir))
			}
		}
	}
	path = append(path, DefaultPath)
	vars["PATH"] = strings.Join(path, ":")
	vars["HOME"] = plan.payload.Home
	vars["USER"] = hostmode.AgentUser
	vars["LOGNAME"] = hostmode.AgentUser
	vars["COMPOSE_PROJECT_NAME"] = "aixle-s" + strconv.FormatInt(plan.sessionID, 10)
	vars["AIXLE_SUPPORT_CONTAINER"] = plan.name
	return vars
}

// WriteEnvFile writes the session's environment file: NAME=value entries each ended
// by a NUL byte, sorted, root-only (§9: it holds the session's secrets).
func WriteEnvFile(path string, vars map[string]string) error {
	names := make([]string, 0, len(vars))
	for k := range vars {
		names = append(names, k)
	}
	sort.Strings(names)
	var buf bytes.Buffer
	for _, k := range names {
		buf.WriteString(k + "=" + vars[k])
		buf.WriteByte(0)
	}
	return fsutil.WriteFileAtomic(path, buf.Bytes(), 0o600)
}

func (b *Backend) openListener(sessionID int64, port int) *protocol.Result {
	err := b.Proxy.OpenListener(sessionID, port)
	if err == nil {
		return nil
	}
	var r protocol.Result
	if isAddrInUse(err) {
		r = protocol.ErrorResult(docker.ClassProxyPortInUse, fmt.Sprintf("the session's proxy port 127.0.0.1:%d on this machine is in use (%v)", port, err))
	} else {
		r = protocol.ErrorResult(docker.ClassProxyStartFailed, fmt.Sprintf("starting the callback proxy on 127.0.0.1:%d failed: %v", port, err))
	}
	return &r
}

func (b *Backend) closeProxy(sessionID int64) {
	if b.Proxy != nil {
		b.Proxy.Close(sessionID)
	}
}

// supportSpec is the support container (§3.5 step 3, D-20b-1, D-20b-3): the stock
// image as root, the machine's network and pids, Docker's default capabilities and
// seccomp profile plus SupportCapabilities, the machine's root at /host, the CA
// directory, the MITM log directory and the workspace.
func (b *Backend) supportSpec(plan *startPlan, caDir string) (*container.Config, *container.HostConfig) {
	vars := map[string]string{}
	for k, v := range plan.payload.Env {
		vars[k] = v
	}
	delete(vars, paneCommand)
	for i, name := range tunnelEnv {
		vars[name] = strconv.Itoa(plan.ports[i])
	}
	vars["MITM_PROXY_PORT"] = strconv.Itoa(plan.payload.MitmPort)
	vars["MITMPROXY_DIR"] = mitmTarget
	vars["AIXLE_BIND_HOST"] = "127.0.0.1"
	vars["AIXLE_HOST_SUPPORT"] = "true"
	vars["AIXLE_HOST_ROOT"] = HostRootTarget
	vars["AIXLE_PANE_SHELL"] = PaneShell
	vars["AIXLE_ENV_FILE"] = EnvFile(b.StateDir, b.Key)
	vars["AIXLE_IDE_UID"] = strconv.Itoa(b.agentUID())
	// With the machine's pid namespace tini is not pid 1, so it reaps the
	// services' zombies only as a registered subreaper.
	vars["TINI_SUBREAPER"] = "1"
	env := make([]string, 0, len(vars))
	for k, v := range vars {
		env = append(env, k+"="+v)
	}
	sort.Strings(env)
	labels := map[string]string{
		docker.LabelEnvironment: b.Key,
		docker.LabelSession:     strconv.FormatInt(plan.sessionID, 10),
		docker.LabelRole:        RoleSupport,
		docker.LabelProxyPort:   strconv.Itoa(plan.payload.ProxyPort),
		docker.LabelTunnelPorts: strings.ReplaceAll(joinPorts(plan.ports), ", ", ","),
	}
	config := &container.Config{
		Image:      plan.ref,
		User:       "0",
		Env:        env,
		Entrypoint: []string{"/usr/bin/tini", "--", SupportScript},
		Cmd:        []string{},
		WorkingDir: hostmode.Workspace,
		Labels:     labels,
	}
	hostConfig := &container.HostConfig{
		NetworkMode: "host",
		PidMode:     "host",
		CapAdd:      SupportCapabilities,
		Binds: []string{
			"/:" + HostRootTarget,
			caDir + ":" + mitmTarget,
			hostmode.MitmDir + ":" + hostmode.MitmDir,
			hostmode.Workspace + ":" + hostmode.Workspace,
		},
		RestartPolicy: container.RestartPolicy{Name: container.RestartPolicyDisabled},
	}
	return config, hostConfig
}

func (b *Backend) startSupport(ctx context.Context, api StartAPI, plan *startPlan, caDir string) (string, *protocol.Result) {
	fail := func(class, format string, args ...any) (string, *protocol.Result) {
		r := protocol.ErrorResult(class, fmt.Sprintf(format, args...))
		return "", &r
	}
	config, hostConfig := b.supportSpec(plan, caDir)
	created, err := api.ContainerCreate(ctx, client.ContainerCreateOptions{
		Name: plan.name, Config: config, HostConfig: hostConfig, Platform: docker.ImagePlatform(ctx, api, plan.ref),
	})
	if err != nil {
		if ctx.Err() != nil {
			// The daemon may have made the container before the answer was cut.
			b.removeQuietly(ctx, api, plan.name)
		}
		if r := pastDeadline(ctx, "creating "+plan.name); r != nil {
			return "", r
		}
		return fail(docker.ClassContainerStartFailed, "creating %s failed: %v", plan.name, err)
	}
	if _, err := api.ContainerStart(ctx, created.ID, client.ContainerStartOptions{}); err != nil {
		b.removeQuietly(ctx, api, created.ID)
		return fail(docker.ClassContainerStartFailed, "starting %s failed: %v", plan.name, err)
	}
	return created.ID, nil
}

func (b *Backend) abandonSupport(ctx context.Context, sessionID int64, id string) {
	if b.Tunnel != nil {
		b.Tunnel.Clear(sessionID)
	}
	if api, ok := b.API.(StartAPI); ok {
		b.removeQuietly(ctx, api, id)
	}
	b.closeProxy(sessionID)
}

func (b *Backend) readyTimeout() time.Duration {
	if b.ReadyTimeout <= 0 {
		return 2 * time.Minute
	}
	return b.ReadyTimeout
}

func (b *Backend) pollInterval() time.Duration {
	if b.PollInterval <= 0 {
		return 250 * time.Millisecond
	}
	return b.PollInterval
}

// waitReady waits for the script's ready line and for the CA certificate mitmdump
// writes into the mounted directory (§3.5 step 4).
func (b *Backend) waitReady(ctx context.Context, api StartAPI, id, caPEM string) *protocol.Result {
	fail := func(class, format string, args ...any) *protocol.Result {
		r := protocol.ErrorResult(class, fmt.Sprintf(format, args...))
		return &r
	}
	waitCtx, cancel := context.WithTimeout(ctx, b.readyTimeout())
	defer cancel()
	ready, ca := false, false
	var stdout, stderr string
	for {
		if !ready {
			var err error
			stdout, stderr, err = b.containerOutput(waitCtx, api, id)
			ready = err == nil && strings.Contains(stdout, ReadyLine)
		}
		if !ca {
			info, err := os.Stat(caPEM)
			ca = err == nil && info.Size() > 0
		}
		if ready && ca {
			return nil
		}
		inspected, err := api.ContainerInspect(waitCtx, id, client.ContainerInspectOptions{})
		if err == nil && inspected.Container.State != nil && !inspected.Container.State.Running && inspected.Container.State.Status != container.StateCreated {
			stdout, stderr, _ = b.containerOutput(context.WithoutCancel(ctx), api, id)
			return fail(ClassSupportContainerUnusable, "the support container exited (%d) before it was ready: %s", inspected.Container.State.ExitCode, tail(stdout+stderr, 2000))
		}
		select {
		case <-waitCtx.Done():
			if r := pastDeadline(ctx, "waiting for the support container"); r != nil {
				return r
			}
			if ready {
				return fail(ClassMitmNotReady, "the support container is ready, and its mitmdump wrote no %s within %s", CACertificate, b.readyTimeout())
			}
			return fail(ClassSupportContainerUnusable, "the support container did not print %q within %s: %s", ReadyLine, b.readyTimeout(), tail(stdout+stderr, 2000))
		case <-time.After(b.pollInterval()):
		}
	}
}

// waitMitmPort waits for mitmdump's port to accept a connection on loopback: the
// certificate is written before the proxy listens, so a live process with the CA
// in place can still have a closed port (`mitm_not_ready`).
func (b *Backend) waitMitmPort(ctx context.Context, port int) *protocol.Result {
	waitCtx, cancel := context.WithTimeout(ctx, b.readyTimeout())
	defer cancel()
	dialer := b.dialer()
	for {
		dctx, dcancel := context.WithTimeout(waitCtx, 2*time.Second)
		conn, err := dialer.Dial(dctx, port)
		dcancel()
		if err == nil {
			conn.Close()
			return nil
		}
		select {
		case <-waitCtx.Done():
			if r := pastDeadline(ctx, "waiting for the MITM port"); r != nil {
				return r
			}
			r := protocol.ErrorResult(ClassMitmNotReady, fmt.Sprintf(
				"the MITM proxy's port %d did not accept a connection within %s: %v", port, b.readyTimeout(), err))
			return &r
		case <-time.After(b.pollInterval()):
		}
	}
}

// checkNamespaces proves the support container can do what the panes' shell does:
// enter pid 1's namespaces (D-20b-1).
func (b *Backend) checkNamespaces(ctx context.Context, api StartAPI, id string) *protocol.Result {
	code, out, err := b.execIn(ctx, api, id, "nsenter", "--target", "1", "--mount", "--uts", "--ipc", "--net", "--pid", "--", "true")
	if err == nil && code == 0 {
		return nil
	}
	r := protocol.ErrorResult(ClassSupportContainerUnusable, fmt.Sprintf(
		"the support container cannot enter the machine's namespaces (exit %d, %v): %s", code, err, tail(out, 500)))
	return &r
}

func (b *Backend) execIn(ctx context.Context, api StartAPI, id string, cmd ...string) (int, string, error) {
	if b.ExecIn != nil {
		return b.ExecIn(ctx, id, cmd...)
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	created, err := api.ExecCreate(ctx, id, client.ExecCreateOptions{Cmd: cmd, AttachStdout: true, AttachStderr: true})
	if err != nil {
		return 0, "", err
	}
	attached, err := api.ExecAttach(ctx, created.ID, client.ExecAttachOptions{})
	if err != nil {
		return 0, "", err
	}
	defer attached.Close()
	var out bytes.Buffer
	if _, err := stdcopy.StdCopy(&out, &out, io.LimitReader(attached.Reader, docker.OutputCap)); err != nil && ctx.Err() == nil {
		return 0, "", err
	}
	for {
		inspected, err := api.ExecInspect(ctx, created.ID, client.ExecInspectOptions{})
		if err != nil {
			return 0, out.String(), err
		}
		if !inspected.Running {
			return inspected.ExitCode, out.String(), nil
		}
		select {
		case <-ctx.Done():
			return 0, out.String(), ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
	}
}

// installTrust puts the CA in the agent's own stores (§3.4, D-20b-9), never in the
// machine's: the certificate for Node, the system bundle and the CA for OpenSSL,
// curl, git and Python, and NSS when the machine has `certutil`.
func (b *Backend) installTrust(ctx context.Context, home, caPEM, bundle, kit string) *protocol.Result {
	fail := func(step string, err error) *protocol.Result {
		r := protocol.ErrorResult(ClassMitmNotReady, fmt.Sprintf("%s failed: %v", step, err))
		return &r
	}
	ca, err := os.ReadFile(caPEM)
	if err != nil {
		return fail("reading the CA certificate", err)
	}
	dir := filepath.Join(home, ".mitmproxy")
	own := func(path string) error { return b.chown(path, b.agentUID(), hostmode.AgentGID) }
	cert := filepath.Join(dir, CACertificate)
	if err := fsutil.WriteFileAtomic(cert, ca, 0o644); err != nil {
		return fail("writing "+cert, err)
	}
	if err := own(cert); err != nil {
		return fail("giving "+cert+" to the agent", err)
	}
	if bundle != "" {
		system, err := os.ReadFile(bundle)
		if err != nil {
			return fail("reading "+bundle, err)
		}
		combined := filepath.Join(dir, CombinedBundle)
		joined := append(append(system, '\n'), ca...)
		if err := fsutil.WriteFileAtomic(combined, joined, 0o644); err != nil {
			return fail("writing "+combined, err)
		}
		if err := own(combined); err != nil {
			return fail("giving "+combined+" to the agent", err)
		}
	}
	if _, err := b.lookPath("certutil"); err != nil {
		b.logger().Info("this machine has no certutil, so the MITM CA is not in the agent's NSS store; Chromium and Playwright will not trust it",
			"environment", b.Key)
		return nil
	}
	script := filepath.Join(kit, "host-bin", "nss-trust-mitm-ca.sh")
	if out, err := b.run(ctx, "setpriv", "--reuid", hostmode.AgentUser, "--regid", hostmode.AgentUser, "--init-groups",
		"env", "HOME="+home, "PATH="+DefaultPath, "bash", script, cert); err != nil {
		b.logger().Warn("importing the MITM CA into the agent's NSS store failed", "environment", b.Key, "error", err, "output", tail(string(out), 500))
	}
	return nil
}

// serveTunnel waits for the five ports to answer on loopback and serves them for the
// session, as `container.start` does with `network: host`.
func (b *Backend) serveTunnel(ctx context.Context, api StartAPI, sessionID int64, id string, ports []int) *protocol.Result {
	waitCtx, cancel := context.WithTimeout(ctx, b.readyTimeout())
	defer cancel()
	dialer := b.dialer()
	pending := ports
	for {
		var left []int
		for _, port := range pending {
			dctx, dcancel := context.WithTimeout(waitCtx, 2*time.Second)
			conn, err := dialer.Dial(dctx, port)
			dcancel()
			if err != nil {
				left = append(left, port)
				continue
			}
			conn.Close()
		}
		if pending = left; len(pending) == 0 {
			b.Tunnel.Set(tunnel.Grant{SessionID: sessionID, Ports: ports, Dialer: dialer})
			return nil
		}
		select {
		case <-waitCtx.Done():
			if r := pastDeadline(ctx, "waiting for the session's ports"); r != nil {
				return r
			}
			r := protocol.ErrorResult(ClassSupportContainerUnusable, fmt.Sprintf(
				"the session's ports %s did not answer within %s. The support container was removed", joinPorts(pending), b.readyTimeout()))
			return &r
		case <-time.After(b.pollInterval()):
		}
	}
}

func (b *Backend) dialer() tunnel.Dialer {
	if b.Dialer != nil {
		return b.Dialer
	}
	return tunnel.LoopbackDialer{}
}
