package preflight

import (
	"context"
	"errors"
	"os"
	"os/user"
	"path/filepath"
	"strings"
	"testing"

	"github.com/aixlehq/aixle-runner/internal/hostmode"
)

// hostEnv is a host machine that passes: every tool is found, the user is free,
// and the workspace is absent.
func hostEnv(t *testing.T) *HostEnv {
	t.Helper()
	return &HostEnv{
		LookPath: func(name string) (string, error) { return "/usr/bin/" + name, nil },
		Accounts: hostmode.Accounts{
			LookupUser:  func(name string) (*user.User, error) { return nil, user.UnknownUserError(name) },
			LookupUID:   func(string) (*user.User, error) { return nil, user.UnknownUserIdError(1001) },
			LookupGroup: func(gid string) (*user.Group, error) { return nil, user.UnknownGroupIdError(gid) },
		},
		Workspace: filepath.Join(t.TempDir(), "workspace"),
	}
}

func without(missing ...string) func(string) (string, error) {
	return func(name string) (string, error) {
		for _, m := range missing {
			if name == m {
				return "", errors.New("not found")
			}
		}
		return "/usr/bin/" + name, nil
	}
}

func TestAHostMachineThatPasses(t *testing.T) {
	e := env()
	e.Host = hostEnv(t)
	report, err := Run(context.Background(), e)
	if err != nil {
		t.Fatal(err)
	}
	host, ok := report.Facts()["host"].(map[string]any)
	if !ok || host["ok"] != true || host["agent_user"] != "aixle-agent" || host["agent_uid"] != 1001 {
		t.Fatalf("facts %#v", report.Facts())
	}
	// The host needs no tmux and no python3 (D-20b-8): neither is looked for.
	for _, tool := range []string{"tmux", "python3"} {
		if _, found := report.Host.Tools[tool]; found {
			t.Errorf("%s was looked for", tool)
		}
	}
}

func TestAContainerRunnerReportsNoHostFacts(t *testing.T) {
	report, err := Run(context.Background(), env())
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := report.Facts()["host"]; ok {
		t.Fatalf("facts %#v", report.Facts())
	}
}

func TestHostChecks(t *testing.T) {
	taken := hostmode.Accounts{
		LookupUser:  func(name string) (*user.User, error) { return nil, user.UnknownUserError(name) },
		LookupUID:   func(string) (*user.User, error) { return &user.User{Username: "ubuntu", Uid: "1001"}, nil },
		LookupGroup: func(gid string) (*user.Group, error) { return nil, user.UnknownGroupIdError(gid) },
	}
	state := t.TempDir()
	tests := []struct {
		name    string
		change  func(*HostEnv)
		wantErr string
	}{
		{name: "no bash", change: func(h *HostEnv) { h.LookPath = without("bash") }, wantErr: "need bash"},
		{name: "no tar", change: func(h *HostEnv) { h.LookPath = without("tar") }, wantErr: "need tar"},
		{name: "no git", change: func(h *HostEnv) { h.LookPath = without("git") }, wantErr: "need git"},
		{name: "no curl", change: func(h *HostEnv) { h.LookPath = without("curl") }, wantErr: "need curl"},
		{name: "no nsenter", change: func(h *HostEnv) { h.LookPath = without("nsenter") }, wantErr: "need nsenter"},
		{name: "neither setpriv nor runuser", change: func(h *HostEnv) { h.LookPath = without("setpriv", "runuser") }, wantErr: "setpriv or runuser"},
		{name: "runuser alone is enough", change: func(h *HostEnv) { h.LookPath = without("setpriv") }},
		{name: "setpriv alone is enough", change: func(h *HostEnv) { h.LookPath = without("runuser") }},
		{name: "no tmux and no python3 is fine", change: func(h *HostEnv) { h.LookPath = without("tmux", "python3") }},
		{name: "sudo is not needed when agent_sudo is off", change: func(h *HostEnv) { h.LookPath = without("sudo") }},
		{name: "sudo is needed when agent_sudo is on", change: func(h *HostEnv) { h.AgentSudo = true; h.LookPath = without("sudo") }, wantErr: "needs sudo"},
		{name: "uid 1001 is taken", change: func(h *HostEnv) { h.Accounts = taken }, wantErr: `uid 1001 is taken by the user "ubuntu"`},
		{name: "the workspace is not ours", change: func(h *HostEnv) {
			if err := os.Mkdir(h.Workspace, 0o755); err != nil {
				t.Fatal(err)
			}
		}, wantErr: "was not made by the runner"},
		{name: "the workspace is ours", change: func(h *HostEnv) {
			if err := os.Mkdir(h.Workspace, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := hostmode.RecordWorkspace(state, h.Workspace); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			e := env()
			e.StateDir = state
			e.Host = hostEnv(t)
			tt.change(e.Host)
			report, err := Run(context.Background(), e)
			if tt.wantErr == "" {
				if err != nil {
					t.Fatal(err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("got %v, want %q", err, tt.wantErr)
			}
			host := report.Facts()["host"].(map[string]any)
			if host["ok"] != false || len(host["problems"].([]string)) == 0 {
				t.Fatalf("the host facts do not carry the failure: %#v", host)
			}
		})
	}
}

func TestEveryFailedHostCheckIsReported(t *testing.T) {
	e := env()
	e.Host = hostEnv(t)
	e.Host.LookPath = without("git", "curl")
	_, err := Run(context.Background(), e)
	if err == nil || !strings.Contains(err.Error(), "need git") || !strings.Contains(err.Error(), "need curl") {
		t.Fatalf("got %v", err)
	}
}

func TestHostChecksRunWhenDockerFails(t *testing.T) {
	e := env()
	e.Docker = fakeDocker{versionErr: errors.New("down")}
	e.Host = hostEnv(t)
	e.Host.LookPath = without("git")
	_, err := Run(context.Background(), e)
	if err == nil || !strings.Contains(err.Error(), "need git") || !strings.Contains(err.Error(), "Docker daemon is not reachable") {
		t.Fatalf("got %v", err)
	}
}
