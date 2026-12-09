package preflight

import (
	"fmt"
	"os/exec"

	"github.com/aixlehq/aixle-runner/internal/hostmode"
)

// HostEnv is what the checks of a host runner inspect. Its zero fields take the
// real machine's.
type HostEnv struct {
	// LookPath finds a program on PATH, exec.LookPath.
	LookPath func(name string) (string, error)
	// Accounts are the user and group lookups.
	Accounts hostmode.Accounts
	// Workspace is the agent's directory, hostmode.Workspace.
	Workspace string
	// AgentSudo says `host.agent_sudo` is on, which needs `sudo`. No setting
	// turns it on before row 20f.
	AgentSudo bool
}

// HostReport is what the host checks found.
type HostReport struct {
	// Tools is the path of each program found.
	Tools map[string]string
	// Problems are the failed checks, each as the operator reads it.
	Problems []string
}

// Facts is the report as the `host` block of the facts. The host needs no `tmux`
// and no `python3` (runner-host-mode.md §11.3 D-20b-8): they are not checked.
func (h HostReport) Facts() map[string]any {
	problems := h.Problems
	if problems == nil {
		problems = []string{}
	}
	return map[string]any{
		"ok":         len(h.Problems) == 0,
		"agent_user": hostmode.AgentUser,
		"agent_uid":  hostmode.AgentUID,
		"tools":      h.Tools,
		"problems":   problems,
	}
}

// requiredTools are the programs a host session needs. `curl` is called by the
// cloud-role helpers, `nsenter` and `setpriv` by the shim of the support
// container.
var requiredTools = []string{"bash", "tar", "git", "curl", "nsenter"}

// run makes the host checks. stateDir is where the install recorded that it made
// the workspace. Each failed check is one error.
func (h HostEnv) run(stateDir string) (HostReport, []error) {
	if h.LookPath == nil {
		h.LookPath = exec.LookPath
	}
	if h.Workspace == "" {
		h.Workspace = hostmode.Workspace
	}
	report := HostReport{Tools: map[string]string{}}
	var failures []error
	fail := func(format string, args ...any) {
		err := fmt.Errorf(format, args...)
		failures = append(failures, err)
		report.Problems = append(report.Problems, err.Error())
	}

	find := func(name string) bool {
		path, err := h.LookPath(name)
		if err != nil {
			return false
		}
		report.Tools[name] = path
		return true
	}
	for _, tool := range requiredTools {
		if !find(tool) {
			fail("host sessions need %s on the machine, and it was not found", tool)
		}
	}
	// util-linux gives one of the two; setpriv is the one the shim uses first.
	if !find("setpriv") && !find("runuser") {
		fail("host sessions need setpriv or runuser (util-linux) on the machine, and neither was found")
	}
	if h.AgentSudo && !find("sudo") {
		fail("host.agent_sudo is on, which needs sudo on the machine, and it was not found")
	}

	if err := hostmode.CheckIdentity(h.Accounts); err != nil {
		fail("%v", err)
	}
	if err := hostmode.CheckWorkspace(h.Workspace, stateDir); err != nil {
		fail("%v", err)
	}
	return report, failures
}
