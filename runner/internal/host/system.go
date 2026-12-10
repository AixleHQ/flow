package host

import (
	"bufio"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

// Processes lists and ends the processes of a uid.
type Processes interface {
	PIDs(uid int) ([]int, error)
	Kill(pid int) error
}

func (b *Backend) processes() Processes {
	if b.Processes == nil {
		return procFS{}
	}
	return b.Processes
}

// procFS reads /proc. Every process has a directory whose status file names the
// real uid.
type procFS struct{}

func (procFS) PIDs(uid int) ([]int, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	var pids []int
	for _, e := range entries {
		pid, err := strconv.Atoi(e.Name())
		if err != nil {
			continue
		}
		owner, err := realUID(pid)
		if errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ESRCH) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if owner == uid {
			pids = append(pids, pid)
		}
	}
	return pids, nil
}

func realUID(pid int) (int, error) {
	f, err := os.Open(filepath.Join("/proc", strconv.Itoa(pid), "status"))
	if err != nil {
		return -1, err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if rest, ok := strings.CutPrefix(sc.Text(), "Uid:"); ok {
			fields := strings.Fields(rest)
			if len(fields) == 0 {
				break
			}
			return strconv.Atoi(fields[0])
		}
	}
	if err := sc.Err(); err != nil {
		return -1, err
	}
	return -1, fmt.Errorf("process %d has no Uid line in its status", pid)
}

func (procFS) Kill(pid int) error { return syscall.Kill(pid, syscall.SIGKILL) }

// The runner's record of the homes of the sessions the workspace has seen
// (§4.1): `host.start` adds the runtime's HOME, a scrub empties each. It is in the
// state directory, which only root writes.
const homesFile = "host-homes"

func homesPath(stateDir string) string { return filepath.Join(stateDir, homesFile) }

// ReadHomes are the recorded homes, one path per line.
func ReadHomes(stateDir string) ([]string, error) {
	raw, err := os.ReadFile(homesPath(stateDir))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("reading the record of the agent's homes: %w", err)
	}
	var homes []string
	for _, line := range strings.Split(string(raw), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			homes = append(homes, line)
		}
	}
	return homes, nil
}

// RecordHome adds a home to the record, once. `host.start` calls it.
func RecordHome(stateDir, home string) error {
	if !safeHome(home) {
		return fmt.Errorf("%q is not a path the runner may empty as a home", home)
	}
	homes, err := ReadHomes(stateDir)
	if err != nil {
		return err
	}
	for _, h := range homes {
		if h == home {
			return nil
		}
	}
	f, err := os.OpenFile(homesPath(stateDir), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return fmt.Errorf("recording the home %s: %w", home, err)
	}
	defer f.Close()
	if _, err := f.WriteString(home + "\n"); err != nil {
		return fmt.Errorf("recording the home %s: %w", home, err)
	}
	return nil
}
