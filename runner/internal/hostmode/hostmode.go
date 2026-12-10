// Package hostmode holds what a machine installed for the `host` execution mode
// has in common between the installer (internal/service) and the preflight
// (internal/preflight): the agent's OS user, its directories, the mode persisted
// in the runner's state, the record of the workspace directory, and the two checks that say whether the user and the
// workspace directory may be taken (docs/design/agent-runtimes/runner-host-mode.md
// §3.3, §3.7, §11.3 D-20b-9).
package hostmode

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/aixlehq/aixle-runner/internal/fsutil"
)

const (
	// AgentUser is the OS user the agent runs as on the machine.
	AgentUser = "aixle-agent"
	// AgentUID and AgentGID are the user's ids (`Agents::BaseAdapter#container_uid`).
	AgentUID = 1001
	AgentGID = 1001
	// DockerGroup is the group the agent user is in.
	DockerGroup = "docker"
	// Workspace is the directory the agent works in: owned by AgentUID, mode 0755.
	Workspace = "/workspace"
	// WorkspaceRecord is the file of the state directory that says the install made
	// Workspace, so a directory of that name which something else made is told from
	// ours. It is in the state directory, which only root writes, and not in
	// Workspace: the agent owns Workspace, and `env.reset` empties it (§4.1).
	WorkspaceRecord = "workspace"
	// OptDir is the runner's own directory for the kit (row 20e): root's, 0755.
	OptDir = "/opt/aixle"
	// MitmDir holds the MITM log: root, group AgentGID, 2775 (D-20b-9).
	MitmDir = "/var/log/mitm"
	// ModeFile is the file of the state directory that holds the mode.
	ModeFile = "execution_mode"
	// Host is the content of ModeFile of a host runner. A runner with no file is a
	// container runner.
	Host = "host"
)

// Read says whether the state directory in stateDir is a host runner's. A missing
// file, or an empty stateDir, is a container runner. A file with anything other
// than the host mode is an error: the runner would choose a backend by guessing.
func Read(stateDir string) (bool, error) {
	if stateDir == "" {
		return false, nil
	}
	raw, err := os.ReadFile(filepath.Join(stateDir, ModeFile))
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("reading the execution mode: %w", err)
	}
	if strings.TrimSpace(string(raw)) != Host {
		return false, fmt.Errorf("%s holds %q: the only mode it may hold is %q", filepath.Join(stateDir, ModeFile), strings.TrimSpace(string(raw)), Host)
	}
	return true, nil
}

// Write persists the mode: the file for a host runner, no file for a container
// runner. The state directory must exist.
func Write(stateDir string, host bool) error {
	path := filepath.Join(stateDir, ModeFile)
	if host {
		if err := fsutil.WriteFileAtomic(path, []byte(Host+"\n"), 0o644); err != nil {
			return fmt.Errorf("persisting the execution mode: %w", err)
		}
		return nil
	}
	if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("removing the execution mode: %w", err)
	}
	return nil
}

// Accounts are the lookups of the system's users and groups, replaced in tests.
// A nil field is the real lookup.
type Accounts struct {
	LookupUser  func(name string) (*user.User, error)
	LookupUID   func(uid string) (*user.User, error)
	LookupGroup func(gid string) (*user.Group, error)
}

// CheckIdentity says whether the agent user can be created or is ours: uid 1001
// and gid 1001 are free or are AgentUser's, and a user called AgentUser has uid
// 1001. Anything else is an error that names who holds what.
func CheckIdentity(a Accounts) error {
	if a.LookupUser == nil {
		a.LookupUser = user.Lookup
	}
	if a.LookupUID == nil {
		a.LookupUID = user.LookupId
	}
	if a.LookupGroup == nil {
		a.LookupGroup = user.LookupGroupId
	}
	uid, gid := strconv.Itoa(AgentUID), strconv.Itoa(AgentGID)

	if holder, err := a.LookupUID(uid); err == nil {
		if holder.Username != AgentUser {
			return fmt.Errorf("uid %s is taken by the user %q: host sessions need it for %s", uid, holder.Username, AgentUser)
		}
	} else if !isUnknown(err) {
		return fmt.Errorf("looking up uid %s: %w", uid, err)
	}
	if named, err := a.LookupUser(AgentUser); err == nil {
		if named.Uid != uid {
			return fmt.Errorf("the user %s exists with uid %s: host sessions need uid %s", AgentUser, named.Uid, uid)
		}
	} else if !isUnknown(err) {
		return fmt.Errorf("looking up the user %s: %w", AgentUser, err)
	}
	if holder, err := a.LookupGroup(gid); err == nil {
		if holder.Name != AgentUser {
			return fmt.Errorf("gid %s is taken by the group %q: host sessions need it for %s", gid, holder.Name, AgentUser)
		}
	} else if !isUnknown(err) {
		return fmt.Errorf("looking up gid %s: %w", gid, err)
	}
	return nil
}

func isUnknown(err error) bool {
	var u user.UnknownUserIdError
	var n user.UnknownUserError
	var g user.UnknownGroupIdError
	return errors.As(err, &u) || errors.As(err, &n) || errors.As(err, &g)
}

// RecordWorkspace records in the state directory that the install made dir. The
// state directory must exist.
func RecordWorkspace(stateDir, dir string) error {
	if err := fsutil.WriteFileAtomic(filepath.Join(stateDir, WorkspaceRecord), []byte(dir+"\n"), 0o600); err != nil {
		return fmt.Errorf("recording the workspace directory: %w", err)
	}
	return nil
}

// CheckWorkspace says whether dir is absent or ours: a directory the state
// directory records as made by the install. Anything else, a file, or a directory
// the install did not make, is an error.
func CheckWorkspace(dir, stateDir string) error {
	info, err := os.Stat(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("checking %s: %w", dir, err)
	}
	if !info.IsDir() {
		return fmt.Errorf("%s exists and is not a directory", dir)
	}
	record, err := os.ReadFile(filepath.Join(stateDir, WorkspaceRecord))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("reading the record of %s: %w", dir, err)
	}
	if err != nil || strings.TrimSpace(string(record)) != dir {
		return fmt.Errorf("%s exists and was not made by the runner (its state records no such directory): host sessions need it for the agent's workspace", dir)
	}
	return nil
}
