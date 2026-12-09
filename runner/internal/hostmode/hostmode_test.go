package hostmode

import (
	"os"
	"os/user"
	"path/filepath"
	"strings"
	"testing"
)

func TestTheModeIsPersistedAndRemoved(t *testing.T) {
	dir := t.TempDir()
	if host, err := Read(dir); err != nil || host {
		t.Fatalf("a state with no mode file: host %v, err %v", host, err)
	}
	if err := Write(dir, true); err != nil {
		t.Fatal(err)
	}
	if host, err := Read(dir); err != nil || !host {
		t.Fatalf("after Write(true): host %v, err %v", host, err)
	}
	if err := Write(dir, false); err != nil {
		t.Fatal(err)
	}
	if host, err := Read(dir); err != nil || host {
		t.Fatalf("after Write(false): host %v, err %v", host, err)
	}
	if err := Write(dir, false); err != nil {
		t.Fatalf("removing a mode that is not there: %v", err)
	}
}

func TestAnEmptyStateDirIsAContainerRunner(t *testing.T) {
	if host, err := Read(""); err != nil || host {
		t.Fatalf("host %v, err %v", host, err)
	}
}

func TestAModeThatIsNotHostIsAnError(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, ModeFile), []byte("hots\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Read(dir); err == nil || !strings.Contains(err.Error(), `"hots"`) {
		t.Fatalf("got %v", err)
	}
}

func accounts(users map[string]*user.User, groups map[string]*user.Group) Accounts {
	return Accounts{
		LookupUser: func(name string) (*user.User, error) {
			if u, ok := users[name]; ok {
				return u, nil
			}
			return nil, user.UnknownUserError(name)
		},
		LookupUID: func(uid string) (*user.User, error) {
			for _, u := range users {
				if u.Uid == uid {
					return u, nil
				}
			}
			return nil, user.UnknownUserIdError(1001)
		},
		LookupGroup: func(gid string) (*user.Group, error) {
			if g, ok := groups[gid]; ok {
				return g, nil
			}
			return nil, user.UnknownGroupIdError(gid)
		},
	}
}

func TestCheckIdentity(t *testing.T) {
	ours := &user.User{Username: AgentUser, Uid: "1001", Gid: "1001"}
	tests := []struct {
		name    string
		users   map[string]*user.User
		groups  map[string]*user.Group
		wantErr string
	}{
		{name: "nothing exists yet"},
		{name: "the agent exists", users: map[string]*user.User{AgentUser: ours}, groups: map[string]*user.Group{"1001": {Name: AgentUser, Gid: "1001"}}},
		{name: "uid 1001 is taken", users: map[string]*user.User{"ubuntu": {Username: "ubuntu", Uid: "1001"}}, wantErr: `uid 1001 is taken by the user "ubuntu"`},
		{name: "the agent has another uid", users: map[string]*user.User{AgentUser: {Username: AgentUser, Uid: "2000"}}, wantErr: "exists with uid 2000"},
		{name: "gid 1001 is taken", groups: map[string]*user.Group{"1001": {Name: "builders", Gid: "1001"}}, wantErr: `gid 1001 is taken by the group "builders"`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := CheckIdentity(accounts(tt.users, tt.groups))
			if tt.wantErr == "" && err != nil {
				t.Fatal(err)
			}
			if tt.wantErr != "" && (err == nil || !strings.Contains(err.Error(), tt.wantErr)) {
				t.Fatalf("got %v, want %q", err, tt.wantErr)
			}
		})
	}
}

func TestCheckWorkspace(t *testing.T) {
	root := t.TempDir()
	state := filepath.Join(root, "state")
	if err := os.Mkdir(state, 0o700); err != nil {
		t.Fatal(err)
	}

	if err := CheckWorkspace(filepath.Join(root, "absent"), state); err != nil {
		t.Fatalf("an absent directory: %v", err)
	}

	foreign := filepath.Join(root, "foreign")
	if err := os.Mkdir(foreign, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := CheckWorkspace(foreign, state); err == nil || !strings.Contains(err.Error(), "was not made by the runner") {
		t.Fatalf("a directory the state does not record: %v", err)
	}

	ours := filepath.Join(root, "ours")
	if err := os.Mkdir(ours, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := RecordWorkspace(state, ours); err != nil {
		t.Fatal(err)
	}
	if err := CheckWorkspace(ours, state); err != nil {
		t.Fatalf("a directory the state records: %v", err)
	}
	// What the agent does to its own directory changes nothing: the record is not in it.
	if err := os.WriteFile(filepath.Join(ours, "file"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(ours, "file")); err != nil {
		t.Fatal(err)
	}
	if err := CheckWorkspace(ours, state); err != nil {
		t.Fatalf("the recorded directory after it was emptied: %v", err)
	}
	// The record names one directory: another one that exists is still foreign.
	if err := CheckWorkspace(foreign, state); err == nil {
		t.Fatal("a directory other than the recorded one was taken as ours")
	}

	file := filepath.Join(root, "file")
	if err := os.WriteFile(file, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := CheckWorkspace(file, state); err == nil || !strings.Contains(err.Error(), "not a directory") {
		t.Fatalf("a file: %v", err)
	}
}
