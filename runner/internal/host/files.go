package host

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// RunWriteFile is `write_file`: one file on the machine, with its mode and owner
// mapped as §3.3 says. Missing parent directories are created, owned by root with
// mode 0755, as the archive API does in a container. The file is written to a
// temporary name beside its target and renamed into place, so an existing file, or
// a symlink the agent put there, is replaced and never written through, and a
// reader never sees half a file.
func (b *Backend) RunWriteFile(ctx context.Context, sessionID int64, p docker.WriteFilePayload, content []byte) protocol.Result {
	if _, r := b.requireSession(ctx, sessionID, false); r != nil {
		return *r
	}
	mode, uid, gid := os.FileMode(0o644), 0, 0
	if p.Mode != nil {
		mode = os.FileMode(*p.Mode).Perm() | specialBits(*p.Mode)
	}
	if p.UID != nil {
		uid = *p.UID
	}
	if p.GID != nil {
		gid = *p.GID
	}
	uid, r := mapUID(uid)
	if r != nil {
		return *r
	}
	gid, r = mapGID(gid)
	if r != nil {
		return *r
	}

	dir := filepath.Dir(p.Path)
	if err := b.makeParents(dir, uid, gid); err != nil {
		return protocol.ErrorResult(docker.ClassWriteFailed, fmt.Sprintf("creating the directory of %s failed: %v", p.Path, err))
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(p.Path)+".aixle-*")
	if err != nil {
		return protocol.ErrorResult(docker.ClassWriteFailed, fmt.Sprintf("writing %s failed: %v", p.Path, err))
	}
	name := tmp.Name()
	fail := func(err error) protocol.Result {
		tmp.Close()
		_ = os.Remove(name)
		return protocol.ErrorResult(docker.ClassWriteFailed, fmt.Sprintf("writing %s failed: %v", p.Path, err))
	}
	if _, err := tmp.Write(content); err != nil {
		return fail(err)
	}
	// Owner before mode: chown clears the setuid and setgid bits.
	if err := b.chown(name, uid, gid); err != nil {
		return fail(err)
	}
	if err := tmp.Chmod(mode); err != nil {
		return fail(err)
	}
	if err := tmp.Close(); err != nil {
		return fail(err)
	}
	if err := os.Rename(name, p.Path); err != nil {
		_ = os.Remove(name)
		return protocol.ErrorResult(docker.ClassWriteFailed, fmt.Sprintf("writing %s failed: %v", p.Path, err))
	}
	return protocol.Result{Status: protocol.StatusOK}
}

// makeParents creates the missing directories of dir. Those under a recorded home
// belong to the file's owner: the agent's CLI creates its own state next to a file
// the platform wrote (Cursor's `~/.cursor/sandbox-policies` beside `cli-config.json`),
// and a root-owned `.cursor` would refuse it. Elsewhere they stay root's.
func (b *Backend) makeParents(dir string, uid, gid int) error {
	var missing []string
	for d := dir; ; d = filepath.Dir(d) {
		if _, err := os.Lstat(d); err == nil || filepath.Dir(d) == d {
			break
		}
		missing = append(missing, d)
	}
	homes, _ := ReadHomes(b.StateDir)
	for i := len(missing) - 1; i >= 0; i-- {
		d := missing[i]
		if err := os.Mkdir(d, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
			return err
		}
		if uid != 0 && underAny(d, homes) {
			if err := b.chown(d, uid, gid); err != nil {
				return err
			}
		}
	}
	return nil
}

func underAny(path string, homes []string) bool {
	for _, h := range homes {
		if path != h && strings.HasPrefix(path, strings.TrimSuffix(h, "/")+"/") {
			return true
		}
	}
	return false
}

func specialBits(mode int64) os.FileMode {
	var m os.FileMode
	if mode&0o4000 != 0 {
		m |= os.ModeSetuid
	}
	if mode&0o2000 != 0 {
		m |= os.ModeSetgid
	}
	if mode&0o1000 != 0 {
		m |= os.ModeSticky
	}
	return m
}

// RunReadFile is `read_file`: one regular file of the machine, up to the output
// cap, or uploaded to the payload's slot above it. A symlink is followed once, to
// its target, as the daemon's archive API does; a link to a link is not a file.
func (b *Backend) RunReadFile(ctx context.Context, sessionID int64, p docker.ReadFilePayload) protocol.Result {
	if _, r := b.requireSession(ctx, sessionID, false); r != nil {
		return *r
	}
	path := p.Path
	var info fs.FileInfo
	for follows := 0; ; follows++ {
		var err error
		info, err = os.Lstat(path)
		if errors.Is(err, fs.ErrNotExist) {
			return protocol.ErrorResult(docker.ClassFileNotFound, path+" does not exist on the machine")
		}
		if err != nil {
			return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", path, err))
		}
		if info.Mode()&fs.ModeSymlink != 0 && follows == 0 {
			target, err := os.Readlink(path)
			if err != nil {
				return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", path, err))
			}
			if !filepath.IsAbs(target) {
				target = filepath.Join(filepath.Dir(path), target)
			}
			path = target
			continue
		}
		break
	}
	if !info.Mode().IsRegular() {
		return protocol.ErrorResult(docker.ClassNotAFile, fmt.Sprintf("%s is not a regular file (%s)", path, info.Mode().Type()))
	}
	return docker.ReadFileOutput(ctx, b.uploading(), p, info.Size(), func() (io.ReadCloser, error) {
		// O_NOFOLLOW: the path was a regular file a moment ago; a link put there
		// since is not followed.
		f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%s was removed while it was read", path)
		}
		return f, err
	})
}

// RunLogs is `logs`: the tail of the pane's output file, which the support
// container writes through its mount of the machine (§3.8). Before the agent has
// written anything the file does not exist, and the tail is empty.
func (b *Backend) RunLogs(ctx context.Context, sessionID int64, limit int64) protocol.Result {
	if _, r := b.requireSession(ctx, sessionID, false); r != nil {
		return *r
	}
	f, err := os.Open(b.paths().TerminalLog)
	if errors.Is(err, fs.ErrNotExist) {
		return docker.LogsResult(nil, 0)
	}
	if err != nil {
		return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", b.paths().TerminalLog, err))
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", b.paths().TerminalLog, err))
	}
	size := info.Size()
	if size > limit {
		if _, err := f.Seek(size-limit, io.SeekStart); err != nil {
			return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", b.paths().TerminalLog, err))
		}
	}
	tail, err := docker.ReadTail(f, limit)
	if err != nil {
		return protocol.ErrorResult(docker.ClassReadFailed, fmt.Sprintf("reading %s failed: %v", b.paths().TerminalLog, err))
	}
	return docker.LogsResult(tail, size)
}
