import type { Runner, RunnerSummary } from '@/types/generated';

import { formatDateTime } from 'shared/lib/formatDate';

import { humanize } from './runnerConfig';

/**
 * Words for the schema's keys. The form's fields come from the schema; this only names them, so a
 * key without an entry still renders, under its humanized name.
 */
export const FIELD_COPY: Record<string, { label: string; description?: string }> = {
  container: {
    label: 'Give the agent your toolchain',
    description:
      'The agent runs in the stock agent image. Your machine’s compilers, CLIs and caches reach it only through what you mount into the container.',
  },
  'container.extra_mounts': {
    label: 'Extra mounts',
    description: 'Host directories mounted into the container, e.g. a toolchain directory. Absolute paths only.',
  },
  'container.home_mount': {
    label: 'Home directory mount',
    description: 'Mount a home directory on the machine for dotfiles and user-installed tools.',
  },
  'container.home_mount.path': { label: 'Home directory path' },
  'container.home_mount.writable': { label: 'Writable' },
  'container.cache_mounts': {
    label: 'Cache mounts',
    description: 'Package caches kept between sessions: a named volume, or a path on the machine.',
  },
  'container.acknowledged_writable_mounts': {
    label: 'Writable host mounts',
    description:
      'The agent can write to these paths on the machine, outside what Aixle creates. Scrub removes what Aixle wrote there, not what the agent wrote.',
  },
  'container.workspace_volume': {
    label: 'Keep a workspace volume',
    description: 'Repository checkouts stay on a volume between sessions.',
  },
  'container.image_override': {
    label: 'Image override',
    description:
      'An image built FROM the Aixle base image. Leave empty for the stock agent image. {agent} is replaced with the session agent’s image name, e.g. claude-code, so one value serves every agent. For example ghcr.io/aixlehq/flow-{agent}:develop.',
  },
  'container.resources': { label: 'Resources', description: 'CPU and memory limits for the agent container.' },
  'container.resources.cpus': { label: 'CPUs' },
  'container.resources.memory': { label: 'Memory', description: 'For example 4g or 512m.' },
  'container.network': {
    label: 'Network',
    description: 'host gives the agent the machine’s network, e.g. for a VPN client.',
  },
  'container.pid': { label: 'Process namespace', description: 'host lets the agent see the machine’s processes.' },
  'container.allow_privileged_mounts': {
    label: 'Allow privileged mounts',
    description: 'Required before the Docker socket can be mounted.',
  },
  'container.docker_socket': {
    label: 'Mount the Docker socket',
    description: 'Lets the agent run Docker on the machine.',
  },
  auto_update: { label: 'Auto-update', description: 'The runner updates itself to the recommended version.' },
};

/**
 * Mounts first: they are how a manual machine's toolchain reaches the agent (§6.8). A key that is
 * not listed renders after these, in the schema's order.
 */
export const FIELD_ORDER = [
  'container',
  'container.extra_mounts',
  'container.home_mount',
  'container.cache_mounts',
  'container.acknowledged_writable_mounts',
  'container.workspace_volume',
  'container.image_override',
  'container.resources',
  'container.network',
  'container.pid',
  'container.allow_privileged_mounts',
  'container.docker_socket',
  'auto_update',
];

export const fieldLabel = (path: string): string => FIELD_COPY[path]?.label ?? humanize(path.split('.').pop() ?? path);

export const RUNNER_TYPE_COPY: Record<string, { title: string; description: string }> = {
  manual: {
    title: 'Manual',
    description: 'A machine you operate. You install aixle-runner on it, and sessions run in containers there.',
  },
  coder: {
    title: 'Coder',
    description:
      'Workspaces from a Coder integration. A workspace stays warm for the next session of the runner, or is deleted after every session. Needs an active Coder integration.',
  },
  kubernetes: { title: 'Kubernetes', description: 'A pod per session in your cluster.' },
};

export const runnerTypeTitle = (type: string): string => RUNNER_TYPE_COPY[type]?.title ?? humanize(type);

/** What `reuse_policy` means on each type (§7.1), and the values the type offers. */
export const REUSE_POLICY_COPY: Partial<Record<Runner['runnerType'], Partial<Record<Runner['reusePolicy'], string>>>> =
  {
    manual: {
      reuse:
        'A scrub after every session. Repository checkouts, package caches and pulled images stay on the machine. The session container, its home and credentials, and /workspace/outputs are removed.',
      reset:
        'A reset after every session. The workspace and cache volumes are wiped, so every session clones its repositories again. Pulled images stay, and so does the machine.',
    },
    kubernetes: { fresh: 'A new pod for every session.' },
    coder: {
      reuse:
        'A warm workspace, scrubbed after every session. Repository checkouts, package caches and pulled images stay on it for the next session of this runner. The session container, its home and credentials, and /workspace/outputs are removed.',
      reset:
        'A warm workspace, reset after every session. The workspace and cache volumes are wiped, so every session clones its repositories again. Pulled images, the template’s own disk and the virtual machine stay.',
      fresh: 'A new workspace for every session, deleted after it. Every session waits for the workspace to build.',
    },
  };

/** The values the runner form offers for a type; `kubernetes` has one. */
export const REUSE_POLICIES: Record<Runner['runnerType'], Runner['reusePolicy'][]> = {
  manual: ['reuse', 'reset'],
  coder: ['reuse', 'reset', 'fresh'],
  kubernetes: ['fresh'],
};

/**
 * What a company runner's scrub keeps, and who sees it (§9.4). Shown on a `manual` runner's form and page:
 * with `reuse` the next session on a machine may belong to another project of the company.
 */
const SCRUB_KEPT_NOTE =
  'A scrub removes the session container (the agent home, credential files, MCP config, prompt, context files, /tmp, the proxy CA and logs, every process) and empties /workspace/outputs. It keeps repository checkouts, package caches and pulled images.';

/** Who sees what a scrub kept: a warning, so the form and the runner's page keep it in view. */
export const SCRUB_SHARED_NOTE =
  'On a company runner with reuse, the next session on a machine may belong to another project, and it sees what a scrub kept: the repository checkouts and caches. Use reset, or a project runner, to keep projects apart.';

const SCRUB_PROJECT_NOTE = 'On a project runner, what is kept stays within that project.';

const SCRUB_RESET_NOTE =
  'A reset wipes the workspace and cache volumes after every session. A session that fails is followed by a reset whatever the policy, and a machine whose reset fails is taken out of rotation until you revoke it and register the host again. A failed session does not take a machine out of rotation.';

/** What a writable host mount escapes: a warning, so the runner's page keeps it in view. */
export const SCRUB_WRITABLE_NOTE =
  'A writable host mount (home mount, an extra mount with :rw, a host-path cache mount) is outside every policy: a scrub removes what Aixle wrote there, not what the agent wrote.';

export const SCRUB_NOTES: string[] = [
  SCRUB_KEPT_NOTE,
  SCRUB_SHARED_NOTE,
  SCRUB_PROJECT_NOTE,
  SCRUB_RESET_NOTE,
  SCRUB_WRITABLE_NOTE,
];

/** The scrub notes the runner's page keeps in view; the rest of SCRUB_NOTES is behind the Reuse policy hint. */
export const SCRUB_PAGE_WARNINGS: string[] = [SCRUB_SHARED_NOTE, SCRUB_WRITABLE_NOTE];

/**
 * What the manual form keeps in view: who sees what a scrub kept. The rest of SCRUB_NOTES is in the
 * reuse policy hints and the writable-mounts warning, so the form does not say it twice.
 */
export const SCRUB_FORM_NOTES: string[] = [SCRUB_SHARED_NOTE];

/** The type's own default when the runner does not set one (Runner::DEFAULT_REUSE_POLICY). */
export const DEFAULT_REUSE_POLICY: Record<Runner['runnerType'], Runner['reusePolicy']> = {
  manual: 'reset',
  coder: 'reset',
  kubernetes: 'fresh',
};

export const lastSeen = (runner: Pick<Runner, 'lastSeenAt'>): string =>
  runner.lastSeenAt ? formatDateTime(runner.lastSeenAt) : 'Never';

/** Why a referenced runner cannot take a launch, in the §3.4 wording, or null when it can be tried. */
export function runnerUnusableReason(runner: RunnerSummary): string | null {
  if (runner.deleted) return `Runner "${runner.name}" is deleted.`;
  if (runner.status === 'revoked') return `Runner "${runner.name}" is revoked.`;
  if (runner.status === 'disabled') return `Runner "${runner.name}" is disabled.`;
  return null;
}

/** What the runner form says on the Coder integration select (runner-coder.md §12). */
export const CODER_COST_NOTE =
  'With reuse or reset, the runner’s workspace stays after a session. It keeps running and counts against the integration’s quota and cost until it is revoked, the runner is deleted, or the policy becomes fresh.';

export const CODER_INTEGRATION_NOTES: string[] = [
  'The integration’s workspace pool and quota are shared with whatever else uses it, such as agents that run commands in Coder workspaces.',
  'A fresh runner takes free workspaces of the pool and deletes them after each session.',
  CODER_COST_NOTE,
  'A warm workspace needs the template’s autostop off, or longer than the gap between sessions: a workspace that Coder stopped is retired and the next session builds a new one.',
  'Workspaces come from the integration’s default template.',
];

/** The consequence of editing a `coder` runner's reuse policy. It cannot be undone, so the form keeps it in view. */
export const CODER_POLICY_CHANGE_NOTE =
  'Changing the policy deletes the runner’s idle workspaces: the next session builds a new one.';

/** What the runner form says beside a `coder` runner's reuse policy (runner-coder.md §18.5, §18.11). */
export const CODER_POLICY_NOTES: string[] = [
  'Reset is not a wipe of the virtual machine: it removes what Aixle created on it. Use fresh for a new machine on every session.',
  CODER_POLICY_CHANGE_NOTE,
  'Under reuse, a later session of this runner sees the repository checkouts and caches that earlier sessions left. Use reset or fresh to keep sessions apart.',
  'Give a runner that keeps workspaces an integration of its own, so idle workspaces do not use up the quota other sessions need.',
];

/** What the runner page says of the idle workspaces of a disabled runner (runner-coder.md §18.5). */
export const idleWhileDisabled = (idle: number): string =>
  `${idle} idle ${idle === 1 ? 'workspace stays' : 'workspaces stay'} while the runner is disabled. ${idle === 1 ? 'It keeps' : 'They keep'} costing until the runner is enabled and used, or deleted.`;

/** What the form and the runner page say of host mode (runner-host-mode.md §3.1, §3.9, §4.1, §11.3). */
export const EXECUTION_MODE_COPY: Record<'container' | 'host', { label: string; description: string }> = {
  container: {
    label: 'Container (default)',
    description: 'The agent runs in a container on the workspace, with the container options below.',
  },
  host: {
    label: 'Host',
    description:
      'The agent’s CLI runs on the workspace’s machine, with the template’s toolchain and Docker. The terminal, the IDE, the watcher and the proxy run in one support container.',
  },
};

export const EXECUTION_MODE_LOCKED_NOTE =
  'Chosen when the runner was created. To switch the mode, create a new runner.';

export const HOST_SUDO_COPY = {
  label: 'Agent sudo',
  description:
    'Gives the agent passwordless sudo on the machine. Changes made through sudo are cleaned only by fresh, never by a scrub or a reset. Root through sudo lacks some capabilities, for example NET_ADMIN and SYS_MODULE.',
};

/** The container options stay hidden in host mode except the image override, which names the support container’s image. */
export const HOST_IMAGE_OVERRIDE_NOTE =
  'In host mode the container options are not used. Image override still names the image of the support container and the source of the agent’s CLI.';

/**
 * The guarantee of a host runner, stated next to the reuse policy (§3.9, §4.1). It does not steer to fresh: the
 * administrator picks the policy and takes the risk.
 */
export const HOST_GUARANTEE_NOTES: string[] = [
  'The agent is root-equivalent on the machine. Under reuse and reset it can take the runner’s credential and see later sessions on that workspace.',
  'Objects made by a bare docker run, and changes made through sudo, survive a scrub and a reset.',
  'Fresh deletes the workspace.',
];
