package host

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"syscall"
	"time"

	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/hostmode"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// Paths are the directories the scrub and the reset clean (§4.1).
type Paths struct {
	// Workspace is the agent's workspace; its `outputs` and `.aixle` are emptied by a
	// scrub and all of it by a reset. The directory itself stays.
	Workspace string
	// Temp are the directories whose files owned by the agent are removed.
	Temp []string
	// Emptied are the directories emptied whoever owns what is in them.
	Emptied []string
	// Skel is the skeleton restored into an emptied home.
	Skel string
	// TerminalLog is the pane's output file, which `logs` reads.
	TerminalLog string
}

// DefaultPaths are the machine's.
func DefaultPaths() Paths {
	return Paths{
		Workspace:   hostmode.Workspace,
		Temp:        []string{"/tmp", "/dev/shm/tmux"},
		Emptied:     []string{hostmode.MitmDir},
		Skel:        "/etc/skel",
		TerminalLog: docker.TerminalOutputPath,
	}
}

// composeProject is the project name a host session's `docker compose` uses
// (`COMPOSE_PROJECT_NAME=aixle-s<session id>`, §4.1).
var composeProject = regexp.MustCompile(`^aixle-s[0-9]+$`)

// Result error classes of `env.scrub` and `env.reset` (PROTOCOL.md §6.4).
const (
	classScrubFailed = docker.ClassScrubFailed
	classResetFailed = docker.ClassResetFailed
)

// Scrub is `env.scrub` on a host runner (§4.1): everything of the session is gone
// except the checkouts under /workspace, the kit and the pulled images. The
// payload's `image`, which a container runner's scrub needs, is not used.
func (b *Backend) Scrub(ctx context.Context, raw json.RawMessage) protocol.Result {
	return b.clean(ctx, raw, false)
}

// Reset is `env.reset` on a host runner: the scrub, and the checkouts too.
func (b *Backend) Reset(ctx context.Context, raw json.RawMessage) protocol.Result {
	return b.clean(ctx, raw, true)
}

func (b *Backend) clean(ctx context.Context, raw json.RawMessage, reset bool) protocol.Result {
	class, op := classScrubFailed, "scrub"
	if reset {
		class, op = classResetFailed, "reset"
	}
	if len(raw) > 0 && string(raw) != "null" {
		var p map[string]json.RawMessage
		if err := json.Unmarshal(raw, &p); err != nil {
			return protocol.ErrorResult(docker.ClassInvalidPayload, "the payload is not an object: "+err.Error())
		}
	}
	if b.Key == "" {
		// An empty key would match every unlabelled container.
		return protocol.ErrorResult(class, "the machine's key is not known, so no container can be proved to be its own")
	}
	fail := func(format string, args ...any) protocol.Result {
		return protocol.ErrorResult(class, fmt.Sprintf("the host %s failed: ", op)+fmt.Sprintf(format, args...))
	}

	// 1. The support container, then every process of the agent. A process the
	// support container started is gone with it; what is left was started by the
	// agent's own doing, `nohup` and `setsid` included.
	if b.Tunnel != nil {
		b.Tunnel.ClearAll()
	}
	if b.Proxy != nil {
		defer b.Proxy.CloseAll()
	}
	removed, err := b.removeSupportContainers(ctx)
	if err != nil {
		return fail("%v", err)
	}
	killed, err := b.killAgentProcesses(ctx)
	if err != nil {
		return fail("%v", err)
	}

	// 2. What the agent's Docker commands made, by label (D-20b-10).
	objects, err := b.removeDockerObjects(ctx)
	if err != nil {
		return fail("%v", err)
	}
	removed = append(removed, objects.containers...)
	sort.Strings(removed)

	// 3. Files.
	paths := b.paths()
	homes, err := ReadHomes(b.StateDir)
	if err != nil {
		return fail("%v", err)
	}
	for _, home := range homes {
		if err := b.emptyHome(home, paths.Skel); err != nil {
			return fail("emptying the home %s: %v", home, err)
		}
	}
	for _, dir := range paths.Temp {
		if err := removeOwnedBy(dir, b.agentUID()); err != nil {
			return fail("removing the agent's files under %s: %v", dir, err)
		}
	}
	// The pane's log is written by the support container as root, so the
	// ownership rule above leaves it, and the next session's `logs` would read it.
	if err := os.Remove(paths.TerminalLog); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fail("removing %s: %v", paths.TerminalLog, err)
	}
	for _, dir := range paths.Emptied {
		if err := emptyDir(dir); err != nil {
			return fail("emptying %s: %v", dir, err)
		}
	}
	outputsEmptied := false
	if reset {
		if err := emptyDir(paths.Workspace); err != nil {
			return fail("emptying %s: %v", paths.Workspace, err)
		}
	} else {
		for _, name := range []string{"outputs", ".aixle"} {
			dir := filepath.Join(paths.Workspace, name)
			existed, err := emptyDirIfExists(dir)
			if err != nil {
				return fail("emptying %s: %v", dir, err)
			}
			outputsEmptied = outputsEmptied || (existed && name == "outputs")
		}
	}

	// 4. The session's directory: the environment file and the CA.
	if err := os.RemoveAll(SessionDir(b.StateDir, b.Key)); err != nil {
		return fail("removing the session directory: %v", err)
	}

	// 5. Nothing of the session is left.
	if left, err := b.agentProcesses(); err != nil {
		return fail("%v", err)
	} else if len(left) > 0 {
		return fail("%d processes of uid %d are left", len(left), b.agentUID())
	}
	if c, err := b.supportContainer(ctx); err != nil {
		return protocol.ErrorResult(docker.ClassDockerError, "listing the environment's containers failed: "+err.Error())
	} else if c != nil {
		return fail("the support container %s is left", trimName(c.Name))
	}

	data := map[string]any{
		"removed_containers": nonNil(removed),
		"killed_processes":   killed,
		"removed_networks":   nonNil(objects.networks),
	}
	data["removed_volumes"] = nonNil(objects.volumes)
	if !reset {
		data["outputs_emptied"] = outputsEmptied
	}
	return protocol.Result{Status: protocol.StatusOK, Data: data}
}

func nonNil(s []string) []string {
	if s == nil {
		return []string{}
	}
	sort.Strings(s)
	return s
}

// removeSupportContainers removes every container of the environment with
// `docker rm -f -v`: the support container, and anything else that carries the
// environment's label.
func (b *Backend) removeSupportContainers(ctx context.Context) ([]string, error) {
	res, err := b.API.ContainerList(ctx, client.ContainerListOptions{All: true, Filters: b.environmentFilter()})
	if err != nil {
		return nil, fmt.Errorf("listing the environment's containers: %w", err)
	}
	removed := []string{}
	for _, c := range res.Items {
		if c.Labels[docker.LabelEnvironment] != b.Key {
			continue
		}
		timeout := StopTimeout
		if _, err := b.API.ContainerStop(ctx, c.ID, client.ContainerStopOptions{Timeout: &timeout}); err != nil && !isNotFound(err) && !isNotModified(err) {
			b.logger().Warn("stopping a container of the environment failed; it is removed with force", "container", summaryName(c), "error", err)
		}
		if _, err := b.API.ContainerRemove(ctx, c.ID, client.ContainerRemoveOptions{Force: true, RemoveVolumes: true}); err != nil {
			if isNotFound(err) {
				continue
			}
			return nil, fmt.Errorf("removing the container %s: %w", summaryName(c), err)
		}
		removed = append(removed, summaryName(c))
	}
	return removed, nil
}

type dockerObjects struct{ containers, volumes, networks []string }

// owned says whether a Docker object is the session's: it carries the
// environment's label, a session label, or the compose project of a host session.
func (b *Backend) owned(labels map[string]string) bool {
	return labels[docker.LabelEnvironment] == b.Key ||
		labels[docker.LabelSession] != "" ||
		composeProject.MatchString(labels[LabelComposeProject])
}

func (b *Backend) filters() []client.Filters {
	return []client.Filters{
		b.environmentFilter(),
		make(client.Filters).Add("label", docker.LabelSession),
		make(client.Filters).Add("label", LabelComposeProject),
	}
}

// removeDockerObjects removes the containers, then the networks and the volumes,
// that the session's Docker commands made. Selection is by label only: an object
// made by a bare `docker run` carries none and stays, as the guide says.
func (b *Backend) removeDockerObjects(ctx context.Context) (dockerObjects, error) {
	var out dockerObjects
	seen := map[string]bool{}
	for _, f := range b.filters() {
		res, err := b.API.ContainerList(ctx, client.ContainerListOptions{All: true, Filters: f})
		if err != nil {
			return out, fmt.Errorf("listing containers: %w", err)
		}
		for _, c := range res.Items {
			if seen[c.ID] || !b.owned(c.Labels) {
				continue
			}
			seen[c.ID] = true
			// -v: the anonymous volumes of an image's VOLUME carry no label (D-20b-10).
			if _, err := b.API.ContainerRemove(ctx, c.ID, client.ContainerRemoveOptions{Force: true, RemoveVolumes: true}); err != nil {
				if isNotFound(err) {
					continue
				}
				return out, fmt.Errorf("removing the container %s: %w", summaryName(c), err)
			}
			out.containers = append(out.containers, summaryName(c))
		}
	}
	seen = map[string]bool{}
	for _, f := range b.filters() {
		res, err := b.API.NetworkList(ctx, client.NetworkListOptions{Filters: f})
		if err != nil {
			return out, fmt.Errorf("listing networks: %w", err)
		}
		for _, n := range res.Items {
			if seen[n.ID] || !b.owned(n.Labels) {
				continue
			}
			seen[n.ID] = true
			if _, err := b.API.NetworkRemove(ctx, n.ID, client.NetworkRemoveOptions{}); err != nil {
				if isNotFound(err) {
					continue
				}
				return out, fmt.Errorf("removing the network %s: %w", n.Name, err)
			}
			out.networks = append(out.networks, n.Name)
		}
	}
	seen = map[string]bool{}
	for _, f := range b.filters() {
		res, err := b.API.VolumeList(ctx, client.VolumeListOptions{Filters: f})
		if err != nil {
			return out, fmt.Errorf("listing volumes: %w", err)
		}
		for _, v := range res.Items {
			if seen[v.Name] || !b.owned(v.Labels) {
				continue
			}
			seen[v.Name] = true
			if _, err := b.API.VolumeRemove(ctx, v.Name, client.VolumeRemoveOptions{Force: true}); err != nil {
				if isNotFound(err) {
					continue
				}
				return out, fmt.Errorf("removing the volume %s: %w", v.Name, err)
			}
			out.volumes = append(out.volumes, v.Name)
		}
	}
	return out, nil
}

// killAgentProcesses ends every process of the agent's uid, again and again until
// there is none: a process may fork one more as it dies. It answers how many it
// signalled.
func (b *Backend) killAgentProcesses(ctx context.Context) (int, error) {
	timeout := b.KillTimeout
	if timeout == 0 {
		timeout = 30 * time.Second
	}
	deadline := time.Now().Add(timeout)
	signalled := map[int]bool{}
	for {
		pids, err := b.agentProcesses()
		if err != nil {
			return len(signalled), err
		}
		if len(pids) == 0 {
			return len(signalled), nil
		}
		for _, pid := range pids {
			signalled[pid] = true
			if err := b.processes().Kill(pid); err != nil && !errors.Is(err, syscall.ESRCH) {
				return len(signalled), fmt.Errorf("killing process %d: %w", pid, err)
			}
		}
		if time.Now().After(deadline) {
			return len(signalled), fmt.Errorf("processes of uid %d are still there %s after SIGKILL", b.agentUID(), timeout)
		}
		select {
		case <-ctx.Done():
			return len(signalled), ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
}

func (b *Backend) agentProcesses() ([]int, error) {
	pids, err := b.processes().PIDs(b.agentUID())
	if err != nil {
		return nil, fmt.Errorf("listing the processes of uid %d: %w", b.agentUID(), err)
	}
	return pids, nil
}

// emptyHome removes what is in an agent's home and restores the skeleton. A home
// that is not a directory (a link the agent put there) is removed itself, and never
// followed. The directory is owned by the agent.
func (b *Backend) emptyHome(home, skel string) error {
	if !safeHome(home) {
		return fmt.Errorf("%q is not a path the runner empties", home)
	}
	info, err := os.Lstat(home)
	if err == nil && !info.IsDir() {
		if err := os.Remove(home); err != nil {
			return err
		}
		err = fs.ErrNotExist
	}
	if errors.Is(err, fs.ErrNotExist) {
		if err := os.MkdirAll(home, 0o755); err != nil {
			return err
		}
	} else if err != nil {
		return err
	} else if err := emptyDir(home); err != nil {
		return err
	}
	if err := b.chown(home, b.agentUID(), hostmode.AgentGID); err != nil {
		return err
	}
	if skel == "" {
		return nil
	}
	return b.copySkeleton(skel, home)
}

// safeHome refuses the paths a record could not honestly hold: relative, unclean,
// the root, or a top-level directory.
func safeHome(home string) bool {
	return filepath.IsAbs(home) && filepath.Clean(home) == home && strings.Count(home, "/") >= 2
}

func (b *Backend) copySkeleton(skel, home string) error {
	return filepath.WalkDir(skel, func(path string, d fs.DirEntry, err error) error {
		if errors.Is(err, fs.ErrNotExist) && path == skel {
			return nil
		}
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(skel, path)
		if rel == "." {
			return nil
		}
		target := filepath.Join(home, rel)
		info, err := d.Info()
		if err != nil {
			return err
		}
		switch {
		case d.IsDir():
			if err := os.MkdirAll(target, info.Mode().Perm()); err != nil {
				return err
			}
		case d.Type()&fs.ModeSymlink != 0:
			link, err := os.Readlink(path)
			if err != nil {
				return err
			}
			if err := os.Symlink(link, target); err != nil {
				return err
			}
		case info.Mode().IsRegular():
			content, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			if err := os.WriteFile(target, content, info.Mode().Perm()); err != nil {
				return err
			}
		default:
			return nil
		}
		return b.chown(target, b.agentUID(), hostmode.AgentGID)
	})
}

// emptyDir removes everything inside dir and keeps dir. A missing dir is empty. A
// link is removed, never followed.
func emptyDir(dir string) error {
	_, err := emptyDirIfExists(dir)
	return err
}

func emptyDirIfExists(dir string) (bool, error) {
	info, err := os.Lstat(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if info.Mode()&fs.ModeSymlink != 0 {
		return true, os.Remove(dir)
	}
	if !info.IsDir() {
		return true, fmt.Errorf("%s is not a directory", dir)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return true, err
	}
	for _, e := range entries {
		if err := os.RemoveAll(filepath.Join(dir, e.Name())); err != nil {
			return true, err
		}
	}
	return true, nil
}

// removeOwnedBy removes the files under dir that belong to uid, and the
// directories that belong to it once they are empty: what `find dir -user uid
// -delete` does. It does not follow a link, and does not cross into another
// filesystem, so a mount under /tmp is left alone. A missing dir is clean.
func removeOwnedBy(dir string, uid int) error {
	info, err := os.Lstat(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return nil
	}
	root, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return fmt.Errorf("the owner of %s cannot be read on this system", dir)
	}
	_, err = removeOwnedIn(dir, uid, root.Dev)
	return err
}

// removeOwnedIn walks dir; it answers whether everything in it was removed.
func removeOwnedIn(dir string, uid int, dev uint64) (bool, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false, err
	}
	empty := true
	for _, e := range entries {
		path := filepath.Join(dir, e.Name())
		info, err := os.Lstat(path)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return false, err
		}
		st, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			return false, fmt.Errorf("the owner of %s cannot be read on this system", path)
		}
		if info.IsDir() {
			if st.Dev != dev {
				empty = false
				continue
			}
			sub, err := removeOwnedIn(path, uid, dev)
			if err != nil {
				return false, err
			}
			if sub && int(st.Uid) == uid {
				if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
					return false, err
				}
				continue
			}
			empty = false
			continue
		}
		if int(st.Uid) != uid {
			empty = false
			continue
		}
		if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return false, err
		}
	}
	return empty, nil
}
