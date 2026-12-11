package host_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/host"
	"github.com/aixlehq/aixle-runner/internal/machine"
)

// The host fixtures (runner/protocol/fixtures/v1/ops/host_*.json) are tied to the host
// backend's handlers as docker/fixtures_test.go ties the others to the container
// backend's: every payload a fixture enqueues is one its handler accepts, and every
// error class a fixture posts is one the backend reports.
func TestTheHostFixturesMatchTheHandlers(t *testing.T) {
	files, err := filepath.Glob("../../protocol/fixtures/v1/ops/host_*.json")
	if err != nil || len(files) == 0 {
		t.Fatalf("no host fixtures: %v", err)
	}
	classes := map[string]bool{
		machine.ClassUnsupportedOp: true, machine.ClassInterrupted: true,
		docker.ClassInvalidPayload: true, docker.ClassDockerError: true, docker.ClassNoSessionContainer: true,
		docker.ClassSessionMismatch: true, docker.ClassSessionRequired: true,
		docker.ClassScrubFailed: true, docker.ClassResetFailed: true, host.ClassForbiddenOwner: true,
		docker.ClassContainerExists: true, docker.ClassImagePull: true, docker.ClassContainerStartFailed: true,
		docker.ClassPortsInUse: true, docker.ClassProxyPortInUse: true, docker.ClassProxyStartFailed: true,
		host.ClassHostNotReady: true, host.ClassHomeTaken: true, host.ClassAgentSudoUnavailable: true,
		host.ClassKitFailed: true, host.ClassSupportContainerUnusable: true, host.ClassMitmNotReady: true,
	}
	f := newFixture(t)
	handlers := f.backend.Handlers()
	resultPath := regexp.MustCompile(`^/runner/v1/ops/\{\{([a-z0-9_.]+)\.id\}\}/result$`)
	checked := 0
	for _, file := range files {
		raw, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		var fixture struct {
			Steps []struct {
				Given   string          `json:"given"`
				As      string          `json:"as"`
				Op      string          `json:"op"`
				Session string          `json:"session"`
				Payload json.RawMessage `json:"payload"`
				Request *struct {
					Path string         `json:"path"`
					Body map[string]any `json:"body"`
				} `json:"request"`
			} `json:"steps"`
		}
		if err := json.Unmarshal(raw, &fixture); err != nil {
			t.Fatalf("%s: %v", file, err)
		}
		ops := map[string]string{}
		for _, step := range fixture.Steps {
			if step.Given == "op_enqueued" {
				ops[step.As] = step.Op
				handler, ok := handlers[step.Op]
				if !ok {
					t.Errorf("%s: the host backend has no handler for %s", filepath.Base(file), step.Op)
					continue
				}
				var session *int64
				if step.Session != "" {
					id := int64(7)
					session = &id
				}
				r := handler(context.Background(), session, step.Payload)
				if r.Error != nil && (r.Error.Class == docker.ClassSessionRequired || r.Error.Class == docker.ClassInvalidPayload) {
					t.Errorf("%s: the %s payload %s is refused: %s", filepath.Base(file), step.Op, step.Payload, r.Error.Message)
				}
				checked++
			}
			if step.Request == nil {
				continue
			}
			if m := resultPath.FindStringSubmatch(step.Request.Path); m != nil {
				if e, ok := step.Request.Body["error"].(map[string]any); ok {
					if class, _ := e["class"].(string); !classes[class] {
						t.Errorf("%s: the host backend never reports the class %q", filepath.Base(file), class)
					}
				}
			}
		}
	}
	if checked == 0 {
		t.Fatal("no payload was checked")
	}
}
