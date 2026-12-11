package host

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"

	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"

	"github.com/aixlehq/aixle-runner/internal/docker"
	"github.com/aixlehq/aixle-runner/internal/tunnel"
)

// The life of a host session around `host.start` (runner-host-mode.md §5.2.1, "As
// built (row 20e)"): what the runner serves again after a restart of its own, and
// what a stop that unregisters the machine removes.

// Resume serves a running session's callback proxy and tunnel again after a restart
// of the runner: the support container belongs to the daemon and kept running, the
// listener and the tunnel's table were the runner's. A session whose labels are
// missing or malformed, or whose listener cannot be opened again, has its support
// container stopped, so it fails instead of hanging, as a `network: host` session of
// a container runner does.
func (b *Backend) Resume(ctx context.Context) error {
	c, err := b.supportContainer(ctx)
	if err != nil {
		return fmt.Errorf("finding the session's support container: %w", err)
	}
	if c == nil || c.State == nil || !c.State.Running || c.Config == nil {
		return nil
	}
	labels := c.Config.Labels
	session, proxyPort, ports, problem := supportLabels(labels)
	if problem != "" {
		b.logger().Warn("a host session's support container has an unusable label; stopping it, so the session fails",
			"environment", b.Key, "container", trimName(c.Name), "problem", problem)
		if session > 0 {
			b.closeProxy(session)
			if b.Tunnel != nil {
				b.Tunnel.Clear(session)
			}
		}
		b.stopSupport(ctx, c)
		return nil
	}
	if b.Proxy != nil {
		if r := b.openListener(session, proxyPort); r != nil {
			b.logger().Warn("serving a host session's proxy again failed; stopping its support container, so the session fails",
				"environment", b.Key, "session", session, "error", r.Error.Message)
			b.stopSupport(ctx, c)
			return nil
		}
	}
	if b.Tunnel != nil {
		b.Tunnel.Set(tunnel.Grant{SessionID: session, Ports: ports, Dialer: b.dialer()})
	}
	return nil
}

// supportLabels reads what a restart needs of a support container: the session, the
// callback proxy's port and the five tunnel ports. `problem` names the first label
// that is missing or malformed, and is empty when all three are good. Every label is
// read before anything is served, so a bad one leaves no listener or grant behind.
func supportLabels(labels map[string]string) (session int64, proxyPort int, ports []int, problem string) {
	session, err := strconv.ParseInt(labels[docker.LabelSession], 10, 64)
	if err != nil || session <= 0 {
		return 0, 0, nil, fmt.Sprintf("the %s label %q is not a session id", docker.LabelSession, labels[docker.LabelSession])
	}
	proxyPort, err = strconv.Atoi(labels[docker.LabelProxyPort])
	if err != nil || proxyPort < docker.MinProxyPort || proxyPort > docker.MaxProxyPort {
		return session, 0, nil, fmt.Sprintf("the %s label %q is not a port from %d to %d", docker.LabelProxyPort, labels[docker.LabelProxyPort], docker.MinProxyPort, docker.MaxProxyPort)
	}
	ports = parsePorts(labels[docker.LabelTunnelPorts])
	if len(ports) != len(docker.TunnelSurfaces) {
		return session, 0, nil, fmt.Sprintf("the %s label %q is not %d ports from %d to %d", docker.LabelTunnelPorts, labels[docker.LabelTunnelPorts], len(docker.TunnelSurfaces), docker.MinProxyPort, docker.MaxProxyPort)
	}
	return session, proxyPort, ports, ""
}

func parsePorts(list string) []int {
	var ports []int
	for _, field := range strings.Split(list, ",") {
		p, err := strconv.Atoi(field)
		if err != nil || p < docker.MinProxyPort || p > docker.MaxProxyPort {
			return nil
		}
		ports = append(ports, p)
	}
	return ports
}

func (b *Backend) stopSupport(ctx context.Context, c *container.InspectResponse) {
	timeout := StopTimeout
	if _, err := b.API.ContainerStop(ctx, c.ID, client.ContainerStopOptions{Timeout: &timeout}); err != nil && !isNotFound(err) && !isNotModified(err) {
		b.logger().Warn("stopping the support container failed", "environment", b.Key, "container", trimName(c.Name), "error", err)
	}
}

// Shutdown is what a stop that unregisters a host-mode machine removes before it
// unregisters: what runs for the session, and its secrets. Every container of the
// environment (the support container, a kit's one-shot), every process of the agent,
// the session directory with the environment file and the CA, and the proxy
// listeners. The agent's files, its home and the checkouts stay: the machine leaves
// the platform, and nothing of the platform's is in them that the session did not
// put there. A step that fails does not stop the next one; the errors are joined.
func (b *Backend) Shutdown(ctx context.Context) error {
	if b.Key == "" {
		return errors.New("the machine's key is not known, so no container can be proved to be its own")
	}
	if b.Tunnel != nil {
		b.Tunnel.ClearAll()
	}
	var errs []error
	if _, err := b.removeSupportContainers(ctx); err != nil {
		errs = append(errs, err)
	}
	if _, err := b.killAgentProcesses(ctx); err != nil {
		errs = append(errs, err)
	}
	if err := os.RemoveAll(SessionDir(b.StateDir, b.Key)); err != nil {
		errs = append(errs, fmt.Errorf("removing the session directory: %w", err))
	}
	if b.Proxy != nil {
		b.Proxy.CloseAll()
	}
	return errors.Join(errs...)
}
