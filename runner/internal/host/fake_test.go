package host_test

import (
	"archive/tar"
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	cerrdefs "github.com/containerd/errdefs"
	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/api/types/network"
	"github.com/moby/moby/api/types/volume"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/host"
)

// fakeDaemon is a Docker daemon whose "container" is the machine the test runs on:
// a file path inside it is the same path outside, and an exec runs the command
// with os/exec. So the same absolute paths in a temp directory serve both columns
// of the contract suite, the container backend and the host backend, and a
// divergence is the backends', not the fixtures'.
//
// It answers only what the two backends call for a session: list and inspect of
// containers, exec, the archive API, and the lists of objects for a scrub.
type fakeDaemon struct {
	// logPath is where the container's /tmp/terminal_output.log is.
	logPath string

	mu         sync.Mutex
	containers []fakeContainer
	execs      map[string]*fakeExecState
	removed    []string
	stopped    []string
	volumes    []fakeObject
	networks   []fakeObject
	removedVol []string
	removedNet []string
	n          int
}

type fakeContainer struct {
	ID, Name string
	Labels   map[string]string
	State    container.State
}

type fakeObject struct {
	ID, Name string
	Labels   map[string]string
}

type fakeExecState struct {
	opts   client.ExecCreateOptions
	mu     sync.Mutex
	done   bool
	code   int
	exited chan struct{}
}

func newFakeDaemon(logPath string) *fakeDaemon {
	return &fakeDaemon{logPath: logPath, execs: map[string]*fakeExecState{}}
}

func (d *fakeDaemon) add(c fakeContainer) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.containers = append(d.containers, c)
}

func labelsMatch(labels map[string]string, filters client.Filters) bool {
	for want := range filters["label"] {
		k, v, hasV := strings.Cut(want, "=")
		got, ok := labels[k]
		if !ok || (hasV && got != v) {
			return false
		}
	}
	return true
}

func (d *fakeDaemon) ContainerList(_ context.Context, o client.ContainerListOptions) (client.ContainerListResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	var out []container.Summary
	for _, c := range d.containers {
		if !o.All && !c.State.Running {
			continue
		}
		if labelsMatch(c.Labels, o.Filters) {
			out = append(out, container.Summary{ID: c.ID, Names: []string{"/" + c.Name}, Labels: c.Labels})
		}
	}
	return client.ContainerListResult{Items: out}, nil
}

func (d *fakeDaemon) ContainerInspect(_ context.Context, id string, _ client.ContainerInspectOptions) (client.ContainerInspectResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for _, c := range d.containers {
		if c.ID == id {
			state := c.State
			return client.ContainerInspectResult{Container: container.InspectResponse{
				ID: c.ID, Name: "/" + c.Name, State: &state, Config: &container.Config{Labels: c.Labels},
			}}, nil
		}
	}
	return client.ContainerInspectResult{}, fmt.Errorf("no such container %s: %w", id, cerrdefs.ErrNotFound)
}

func (d *fakeDaemon) ContainerStop(_ context.Context, id string, _ client.ContainerStopOptions) (client.ContainerStopResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			d.containers[i].State = container.State{Status: container.StateExited}
			d.stopped = append(d.stopped, c.Name)
			return client.ContainerStopResult{}, nil
		}
	}
	return client.ContainerStopResult{}, fmt.Errorf("no such container %s: %w", id, cerrdefs.ErrNotFound)
}

func (d *fakeDaemon) ContainerRemove(_ context.Context, id string, o client.ContainerRemoveOptions) (client.ContainerRemoveResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			if !o.Force || !o.RemoveVolumes {
				return client.ContainerRemoveResult{}, fmt.Errorf("a container is removed with -f -v, got %+v", o)
			}
			d.containers = append(d.containers[:i], d.containers[i+1:]...)
			d.removed = append(d.removed, c.Name)
			return client.ContainerRemoveResult{}, nil
		}
	}
	return client.ContainerRemoveResult{}, fmt.Errorf("no such container %s: %w", id, cerrdefs.ErrNotFound)
}

func (d *fakeDaemon) ExecCreate(_ context.Context, id string, o client.ExecCreateOptions) (client.ExecCreateResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.n++
	execID := "exec" + strconv.Itoa(d.n)
	d.execs[execID] = &fakeExecState{opts: o, exited: make(chan struct{})}
	return client.ExecCreateResult{ID: execID}, nil
}

// duplex is the hijacked connection of an exec: reads are the command's output,
// writes are its stdin, and CloseWrite ends the stdin.
type duplex struct {
	out *io.PipeReader
	in  *io.PipeWriter
}

func (c *duplex) Read(p []byte) (int, error)       { return c.out.Read(p) }
func (c *duplex) Write(p []byte) (int, error)      { return c.in.Write(p) }
func (c *duplex) CloseWrite() error                { return c.in.Close() }
func (c *duplex) Close() error                     { _ = c.in.Close(); return c.out.Close() }
func (c *duplex) LocalAddr() net.Addr              { return pipeAddr{} }
func (c *duplex) RemoteAddr() net.Addr             { return pipeAddr{} }
func (c *duplex) SetDeadline(time.Time) error      { return nil }
func (c *duplex) SetReadDeadline(time.Time) error  { return nil }
func (c *duplex) SetWriteDeadline(time.Time) error { return nil }

type pipeAddr struct{}

func (pipeAddr) Network() string { return "pipe" }
func (pipeAddr) String() string  { return "pipe" }

type lockedWriter struct {
	mu sync.Mutex
	w  io.Writer
}

func (l *lockedWriter) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.w.Write(p)
}

func (d *fakeDaemon) ExecAttach(_ context.Context, id string, _ client.ExecAttachOptions) (client.ExecAttachResult, error) {
	d.mu.Lock()
	x := d.execs[id]
	d.mu.Unlock()
	outR, outW := io.Pipe()
	inR, inW := io.Pipe()
	shared := &lockedWriter{w: outW}
	cmd := exec.Command(x.opts.Cmd[0], x.opts.Cmd[1:]...)
	cmd.Dir = x.opts.WorkingDir
	cmd.Env = append([]string{"PATH=" + os.Getenv("PATH")}, x.opts.Env...)
	cmd.SysProcAttr = sysProcAttr()
	cmd.Stdout = &frameWriter{stream: 1, w: shared}
	cmd.Stderr = &frameWriter{stream: 2, w: shared}
	if x.opts.AttachStdin {
		cmd.Stdin = inR
	}
	cmd.WaitDelay = 2 * time.Second
	go func() {
		err := cmd.Run()
		code := 0
		if cmd.ProcessState != nil {
			code = cmd.ProcessState.ExitCode()
		} else if err != nil {
			code = 127
		}
		x.mu.Lock()
		x.done, x.code = true, code
		x.mu.Unlock()
		_ = outW.Close()
	}()
	return client.ExecAttachResult{HijackedResponse: client.NewHijackedResponse(&duplex{out: outR, in: inW}, "application/vnd.docker.multiplexed-stream")}, nil
}

func (d *fakeDaemon) ExecInspect(_ context.Context, id string, _ client.ExecInspectOptions) (client.ExecInspectResult, error) {
	d.mu.Lock()
	x := d.execs[id]
	d.mu.Unlock()
	x.mu.Lock()
	defer x.mu.Unlock()
	return client.ExecInspectResult{ID: id, Running: !x.done, ExitCode: x.code}, nil
}

func (d *fakeDaemon) path(p string) string {
	if p == docker.TerminalOutputPath {
		return d.logPath
	}
	return p
}

func (d *fakeDaemon) CopyToContainer(_ context.Context, _ string, o client.CopyToContainerOptions) (client.CopyToContainerResult, error) {
	tr := tar.NewReader(o.Content)
	for {
		h, err := tr.Next()
		if err == io.EOF {
			return client.CopyToContainerResult{}, nil
		}
		if err != nil {
			return client.CopyToContainerResult{}, err
		}
		target := filepath.Join(o.DestinationPath, h.Name)
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return client.CopyToContainerResult{}, err
		}
		f, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, os.FileMode(h.Mode).Perm())
		if err != nil {
			return client.CopyToContainerResult{}, err
		}
		_, err = io.Copy(f, tr)
		f.Close()
		if err != nil {
			return client.CopyToContainerResult{}, err
		}
		_ = os.Chmod(target, os.FileMode(h.Mode).Perm())
	}
}

func (d *fakeDaemon) CopyFromContainer(_ context.Context, _ string, o client.CopyFromContainerOptions) (client.CopyFromContainerResult, error) {
	path := d.path(o.SourcePath)
	info, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return client.CopyFromContainerResult{}, fmt.Errorf("no such file %s: %w", o.SourcePath, cerrdefs.ErrNotFound)
	}
	if err != nil {
		return client.CopyFromContainerResult{}, err
	}
	stat := container.PathStat{Name: info.Name(), Size: info.Size(), Mode: info.Mode()}
	if info.Mode()&os.ModeSymlink != 0 {
		target, _ := os.Readlink(path)
		if !filepath.IsAbs(target) {
			target = filepath.Join(filepath.Dir(o.SourcePath), target)
		}
		stat.LinkTarget = target
	}
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	if info.Mode().IsRegular() {
		_ = tw.WriteHeader(&tar.Header{Typeflag: tar.TypeReg, Name: info.Name(), Mode: int64(info.Mode().Perm()), Size: info.Size()})
		f, err := os.Open(path)
		if err != nil {
			return client.CopyFromContainerResult{}, err
		}
		_, _ = io.Copy(tw, f)
		f.Close()
	}
	_ = tw.Close()
	return client.CopyFromContainerResult{Content: io.NopCloser(&buf), Stat: stat}, nil
}

func (d *fakeDaemon) VolumeList(_ context.Context, o client.VolumeListOptions) (client.VolumeListResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	var res client.VolumeListResult
	for _, v := range d.volumes {
		if labelsMatch(v.Labels, o.Filters) {
			res.Items = append(res.Items, volumeOf(v))
		}
	}
	return res, nil
}

func (d *fakeDaemon) VolumeRemove(_ context.Context, name string, _ client.VolumeRemoveOptions) (client.VolumeRemoveResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.removedVol = append(d.removedVol, name)
	return client.VolumeRemoveResult{}, nil
}

func (d *fakeDaemon) NetworkList(_ context.Context, o client.NetworkListOptions) (client.NetworkListResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	var res client.NetworkListResult
	for _, n := range d.networks {
		if labelsMatch(n.Labels, o.Filters) {
			res.Items = append(res.Items, networkOf(n))
		}
	}
	return res, nil
}

func (d *fakeDaemon) NetworkRemove(_ context.Context, id string, _ client.NetworkRemoveOptions) (client.NetworkRemoveResult, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.removedNet = append(d.removedNet, id)
	return client.NetworkRemoveResult{}, nil
}

var _ host.DockerAPI = (*fakeDaemon)(nil)

func sysProcAttr() *syscall.SysProcAttr { return &syscall.SysProcAttr{Setpgid: true} }

func volumeOf(v fakeObject) volume.Volume {
	return volume.Volume{Name: v.Name, Labels: v.Labels}
}

func networkOf(n fakeObject) network.Summary {
	var s network.Summary
	s.ID, s.Name, s.Labels = n.ID, n.Name, n.Labels
	return s
}

// frameWriter writes the multiplexed stream a non-TTY exec answers with: an
// 8-byte header (the stream, then the length) before each chunk.
type frameWriter struct {
	stream byte
	w      io.Writer
}

func (f *frameWriter) Write(p []byte) (int, error) {
	frame := make([]byte, 8, 8+len(p))
	frame[0] = f.stream
	binary.BigEndian.PutUint32(frame[4:], uint32(len(p)))
	if _, err := f.w.Write(append(frame, p...)); err != nil {
		return 0, err
	}
	return len(p), nil
}

// dockerAPI makes the fake daemon the docker.API of a container-mode Environment.
type dockerAPI struct {
	docker.API
	d *fakeDaemon
}

func (a dockerAPI) ContainerList(ctx context.Context, o client.ContainerListOptions) (client.ContainerListResult, error) {
	return a.d.ContainerList(ctx, o)
}

func (a dockerAPI) ContainerInspect(ctx context.Context, id string, o client.ContainerInspectOptions) (client.ContainerInspectResult, error) {
	return a.d.ContainerInspect(ctx, id, o)
}

func (a dockerAPI) ExecCreate(ctx context.Context, id string, o client.ExecCreateOptions) (client.ExecCreateResult, error) {
	return a.d.ExecCreate(ctx, id, o)
}

func (a dockerAPI) ExecAttach(ctx context.Context, id string, o client.ExecAttachOptions) (client.ExecAttachResult, error) {
	return a.d.ExecAttach(ctx, id, o)
}

func (a dockerAPI) ExecInspect(ctx context.Context, id string, o client.ExecInspectOptions) (client.ExecInspectResult, error) {
	return a.d.ExecInspect(ctx, id, o)
}

func (a dockerAPI) CopyToContainer(ctx context.Context, id string, o client.CopyToContainerOptions) (client.CopyToContainerResult, error) {
	return a.d.CopyToContainer(ctx, id, o)
}

func (a dockerAPI) CopyFromContainer(ctx context.Context, id string, o client.CopyFromContainerOptions) (client.CopyFromContainerResult, error) {
	return a.d.CopyFromContainer(ctx, id, o)
}

func (d *fakeDaemon) setState(id string, state container.State) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			d.containers[i].State = state
		}
	}
}

func (d *fakeDaemon) drop(id string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			d.containers = append(d.containers[:i], d.containers[i+1:]...)
			return
		}
	}
}

func (d *fakeDaemon) relabel(id, session string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			labels := map[string]string{}
			for k, v := range c.Labels {
				labels[k] = v
			}
			labels[docker.LabelSession] = session
			d.containers[i].Labels = labels
		}
	}
}

// setLabel puts one label on a container, as a restart would find it.
func (d *fakeDaemon) setLabel(id, key, value string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for i, c := range d.containers {
		if c.ID == id {
			labels := map[string]string{}
			for k, v := range c.Labels {
				labels[k] = v
			}
			labels[key] = value
			d.containers[i].Labels = labels
		}
	}
}
