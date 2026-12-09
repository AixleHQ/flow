package service

import (
	"context"
	"os"
	"os/user"
	"path/filepath"
	"strings"
	"testing"

	"github.com/aixlehq/aixle-runner/internal/hostmode"
)

// hostManager is a manager of a fresh machine, installing for host sessions into a
// temporary root.
func hostManager(t *testing.T) (*Manager, *recorder, *[]chown) {
	t.Helper()
	m, rec, chowns := manager(t, false)
	root := filepath.Dir(m.StateDir)
	m.HostSessions = true
	m.WorkspaceDir = filepath.Join(root, "workspace")
	m.OptDir = filepath.Join(root, "opt-aixle")
	m.MitmDir = filepath.Join(root, "var-log-mitm")
	m.Chmod = os.Chmod
	m.Accounts = hostmode.Accounts{
		LookupUser:  func(name string) (*user.User, error) { return nil, user.UnknownUserError(name) },
		LookupUID:   func(string) (*user.User, error) { return nil, user.UnknownUserIdError(1001) },
		LookupGroup: func(gid string) (*user.Group, error) { return nil, user.UnknownGroupIdError(gid) },
	}
	return m, rec, chowns
}

func TestHostInstallMakesTheAgentAndItsDirectories(t *testing.T) {
	m, rec, chowns := hostManager(t)
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}

	want := []string{
		"groupadd --gid 1001 aixle-agent",
		"useradd --uid 1001 --gid 1001 --create-home --shell /bin/bash aixle-agent",
		"usermod --append --groups docker aixle-agent",
		"systemctl daemon-reload",
		"systemctl enable aixle-runner.service",
	}
	if strings.Join(rec.commands, "\n") != strings.Join(want, "\n") {
		t.Fatalf("commands:\n%s\nwant:\n%s", strings.Join(rec.commands, "\n"), strings.Join(want, "\n"))
	}

	modes := map[string]os.FileMode{m.WorkspaceDir: 0o755, m.OptDir: 0o755, m.MitmDir: 0o775 | os.ModeSetgid | os.ModeDir}
	for dir, mode := range modes {
		info, err := os.Stat(dir)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode() != mode|os.ModeDir {
			t.Errorf("%s has mode %v, want %v", dir, info.Mode(), mode|os.ModeDir)
		}
	}
	// The record that the install made /workspace is in the state, and nothing is
	// written into /workspace: the agent owns it and `env.reset` empties it.
	if err := hostmode.CheckWorkspace(m.WorkspaceDir, m.StateDir); err != nil {
		t.Errorf("the state does not record the workspace: %v", err)
	}
	if entries, err := os.ReadDir(m.WorkspaceDir); err != nil || len(entries) != 0 {
		t.Errorf("the workspace is not empty: %v, %v", entries, err)
	}

	owners := map[string][2]int{}
	for _, c := range *chowns {
		owners[c.path] = [2]int{c.uid, c.gid}
	}
	wantOwners := []struct {
		path  string
		owner [2]int
	}{
		{m.WorkspaceDir, [2]int{1001, 1001}},
		{m.OptDir, [2]int{0, 0}},
		{m.MitmDir, [2]int{0, 1001}},
		{m.StateDir, [2]int{0, 0}},
	}
	for _, w := range wantOwners {
		if got, ok := owners[w.path]; !ok || got != w.owner {
			t.Errorf("%s is owned by %v (recorded: %v), want %v", w.path, got, ok, w.owner)
		}
	}
	// The unit runs as root, so no service user is made and the state is root's.
	for _, c := range *chowns {
		if c.uid == serviceUID {
			t.Errorf("%s was handed to the service user", c.path)
		}
	}

	if host, err := hostmode.Read(m.StateDir); err != nil || !host {
		t.Fatalf("the mode was not persisted: host %v, err %v", host, err)
	}

	unit, err := os.ReadFile(filepath.Join(m.UnitDir, UnitName))
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range []string{"User=root", "ExecStart=" + m.Binary + " --mode machine --state-dir " + m.StateDir, "Restart=always", "WantedBy=multi-user.target"} {
		if !strings.Contains(string(unit), line+"\n") {
			t.Errorf("the unit lacks %q:\n%s", line, unit)
		}
	}
	for _, line := range []string{"Group=", "SupplementaryGroups=", "User=aixle-runner"} {
		if strings.Contains(string(unit), "\n"+line) {
			t.Errorf("the unit has %q:\n%s", line, unit)
		}
	}
	for _, setting := range []string{"NoNewPrivileges=", "PrivateTmp="} {
		if strings.Contains(string(unit), "\n"+setting) {
			t.Errorf("the unit sets %s:\n%s", setting, unit)
		}
	}
}

func TestHostInstallKeepsAnExistingAgentAndRunsAgain(t *testing.T) {
	m, rec, _ := hostManager(t)
	m.Accounts = hostmode.Accounts{
		LookupUser: func(string) (*user.User, error) {
			return &user.User{Username: "aixle-agent", Uid: "1001", Gid: "1001"}, nil
		},
		LookupUID: func(string) (*user.User, error) {
			return &user.User{Username: "aixle-agent", Uid: "1001", Gid: "1001"}, nil
		},
		LookupGroup: func(string) (*user.Group, error) { return &user.Group{Name: "aixle-agent", Gid: "1001"}, nil },
	}
	for i := 0; i < 2; i++ {
		rec.commands = nil
		if err := m.Install(context.Background()); err != nil {
			t.Fatalf("install %d: %v", i+1, err)
		}
		for _, c := range rec.commands {
			if strings.HasPrefix(c, "useradd") || strings.HasPrefix(c, "groupadd") {
				t.Fatalf("install %d ran %q for a user that exists", i+1, c)
			}
		}
	}
}

func TestHostInstallKeepsAnExistingGroupAndMakesTheUser(t *testing.T) {
	m, rec, _ := hostManager(t)
	m.Accounts.LookupGroup = func(string) (*user.Group, error) { return &user.Group{Name: "aixle-agent", Gid: "1001"}, nil }
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	var useradd bool
	for _, c := range rec.commands {
		if strings.HasPrefix(c, "groupadd") {
			t.Fatalf("ran %q for a group that exists", c)
		}
		useradd = useradd || strings.HasPrefix(c, "useradd")
	}
	if !useradd {
		t.Fatalf("useradd did not run: %v", rec.commands)
	}
}

func TestHostInstallRefusesATakenUIDBeforeChangingAnything(t *testing.T) {
	m, rec, chowns := hostManager(t)
	m.Accounts.LookupUID = func(string) (*user.User, error) { return &user.User{Username: "ubuntu", Uid: "1001"}, nil }

	err := m.Install(context.Background())
	if err == nil || !strings.Contains(err.Error(), `uid 1001 is taken by the user "ubuntu"`) {
		t.Fatalf("got %v", err)
	}
	if len(rec.commands) != 0 || len(*chowns) != 0 {
		t.Fatalf("changed the machine: %v %v", rec.commands, *chowns)
	}
	for _, dir := range []string{m.WorkspaceDir, m.OptDir, m.MitmDir, filepath.Join(m.UnitDir, UnitName)} {
		if _, err := os.Stat(dir); err == nil {
			t.Errorf("%s was made", dir)
		}
	}
	if host, _ := hostmode.Read(m.StateDir); host {
		t.Error("the mode was persisted")
	}
}

func TestHostInstallRefusesAWorkspaceThatIsNotOurs(t *testing.T) {
	m, rec, _ := hostManager(t)
	if err := os.Mkdir(m.WorkspaceDir, 0o755); err != nil {
		t.Fatal(err)
	}
	err := m.Install(context.Background())
	if err == nil || !strings.Contains(err.Error(), "was not made by the runner") {
		t.Fatalf("got %v", err)
	}
	if len(rec.commands) != 0 {
		t.Fatalf("ran %v", rec.commands)
	}
	if _, err := os.Stat(filepath.Join(m.StateDir, hostmode.WorkspaceRecord)); !os.IsNotExist(err) {
		t.Fatalf("a refused install recorded the workspace as its own: %v", err)
	}
}

func TestHostInstallAgainAfterTheAgentEmptiedTheWorkspace(t *testing.T) {
	m, _, _ := hostManager(t)
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	// What the agent, or `env.reset`, may do: put files in, then remove everything, dotfiles included.
	for _, name := range []string{"repo", ".aixle-host", ".cache"} {
		if err := os.WriteFile(filepath.Join(m.WorkspaceDir, name), nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	entries, err := os.ReadDir(m.WorkspaceDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if err := os.RemoveAll(filepath.Join(m.WorkspaceDir, e.Name())); err != nil {
			t.Fatal(err)
		}
	}
	if err := hostmode.CheckWorkspace(m.WorkspaceDir, m.StateDir); err != nil {
		t.Fatalf("the check-in after the workspace was emptied: %v", err)
	}
	if err := m.Install(context.Background()); err != nil {
		t.Fatalf("a repeated install: %v", err)
	}
}

func TestInstallWithoutTheFlagRemovesTheHostMode(t *testing.T) {
	m, _, _ := manager(t, true)
	if err := hostmode.Write(m.StateDir, true); err != nil {
		t.Fatal(err)
	}
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	if host, err := hostmode.Read(m.StateDir); err != nil || host {
		t.Fatalf("host %v, err %v", host, err)
	}
}

func TestAContainerInstallLeavesTheHostAloneAndTheUnitAsItWas(t *testing.T) {
	m, rec, _ := manager(t, true)
	if err := m.Install(context.Background()); err != nil {
		t.Fatal(err)
	}
	for _, c := range rec.commands {
		if strings.Contains(c, "aixle-agent") {
			t.Errorf("ran %q", c)
		}
	}
	unit, _ := os.ReadFile(filepath.Join(m.UnitDir, UnitName))
	for _, line := range []string{"User=aixle-runner", "Group=aixle-runner", "SupplementaryGroups=docker", "NoNewPrivileges=true", "PrivateTmp=true"} {
		if !strings.Contains(string(unit), "\n"+line+"\n") {
			t.Errorf("the unit lacks %q:\n%s", line, unit)
		}
	}
}
