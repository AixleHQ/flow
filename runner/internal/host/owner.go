package host

import (
	"fmt"
	"os/user"
	"strconv"
	"strings"
	"syscall"

	"github.com/aixlehq/aixle-runner/internal/hostmode"
	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// The uid map (§3.3). The ops name a user in the numbering of the session
// container, where the agent is uid 1001 (`Agents::BaseAdapter#container_uid`) and
// the files an adapter writes for root are uid 0. On the machine the agent is
// `aixle-agent`, uid 1001 too, and root is root. Anything else is refused: the
// machine has users the platform knows nothing about.

func forbidden(what, value string) *protocol.Result {
	r := protocol.ErrorResult(ClassForbiddenOwner, fmt.Sprintf(
		"%s %q is neither the agent user (%s, uid %d) nor root: a host session maps no other owner", what, value, hostmode.AgentUser, hostmode.AgentUID))
	return &r
}

// mapUID is the machine's uid for an op's uid: 0 or the agent's.
func mapUID(uid int) (int, *protocol.Result) {
	switch uid {
	case 0, hostmode.AgentUID:
		return uid, nil
	}
	return 0, forbidden("uid", strconv.Itoa(uid))
}

// mapGID is the machine's gid for an op's gid: 0 or the agent's.
func mapGID(gid int) (int, *protocol.Result) {
	switch gid {
	case 0, hostmode.AgentGID:
		return gid, nil
	}
	return 0, forbidden("gid", strconv.Itoa(gid))
}

// mapUser is the machine's uid and gid of an `exec` `user`: `""` for the agent, a
// name or uid with an optional `:group`. A group alone, `user:group`, must be the
// agent's or root's like the user.
func mapUser(spec string) (uid, gid int, r *protocol.Result) {
	name, group, hasGroup := strings.Cut(spec, ":")
	switch name {
	case "", hostmode.AgentUser, strconv.Itoa(hostmode.AgentUID):
		uid, gid = hostmode.AgentUID, hostmode.AgentGID
	case "root", "0":
		uid, gid = 0, 0
	default:
		return 0, 0, forbidden("user", name)
	}
	if hasGroup {
		switch group {
		case hostmode.AgentUser, strconv.Itoa(hostmode.AgentGID):
			gid = hostmode.AgentGID
		case "root", "0":
			gid = 0
		default:
			return 0, 0, forbidden("group", group)
		}
	}
	return uid, gid, nil
}

// credential is what the agent's process runs with: nil for root, the runner's
// own user, and for the agent its uid, gid and supplementary groups (`docker`
// among them).
func (b *Backend) credential(uid, gid int) (*syscall.Credential, error) {
	if uid == 0 {
		return nil, nil
	}
	if b.Credential != nil {
		cred, err := b.Credential()
		if err != nil || cred == nil {
			return cred, err
		}
		c := *cred
		c.Gid = uint32(gid)
		return &c, nil
	}
	u, err := user.Lookup(hostmode.AgentUser)
	if err != nil {
		return nil, fmt.Errorf("the user %s does not exist: %w", hostmode.AgentUser, err)
	}
	if u.Uid != strconv.Itoa(hostmode.AgentUID) {
		return nil, fmt.Errorf("the user %s has uid %s, not %d", hostmode.AgentUser, u.Uid, hostmode.AgentUID)
	}
	ids, err := u.GroupIds()
	if err != nil {
		return nil, fmt.Errorf("reading the groups of %s: %w", hostmode.AgentUser, err)
	}
	groups := make([]uint32, 0, len(ids))
	for _, id := range ids {
		n, err := strconv.ParseUint(id, 10, 32)
		if err != nil {
			continue
		}
		groups = append(groups, uint32(n))
	}
	return &syscall.Credential{Uid: uint32(uid), Gid: uint32(gid), Groups: groups}, nil
}
