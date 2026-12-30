import registry from '../../../../config/agent_runtimes.json';

import type { AgentType, RetiredAgentType } from './types';

interface AgentRuntime {
  /** Short name, for pickers, tables and badges. */
  label: string;
  /** The product's own name, where the runtime is introduced (profile, onboarding). */
  productName: string;
  vendor: string;
  /** One line introducing the runtime where a user connects it. */
  description: string;
  /** Mantine palette color for the runtime's badges. */
  mantineColor: string;
  /** Where a runtime that takes no reasoning-effort level gets its effort instead. */
  reasoningEffortNote: string | undefined;
}

// Badge color is the one thing the registry leaves to the UI. Keyed by AgentType, so a
// runtime added there does not compile until it has one.
const MANTINE_COLORS: Record<AgentType, string> = {
  claude_code: 'orange',
  cursor_cli: 'violet',
  codex: 'teal',
  antigravity_cli: 'indigo',
  grok: 'gray',
  kiro_cli: 'grape',
  copilot_cli: 'dark',
  opencode: 'lime',
};

const RETIRED_MANTINE_COLORS: Record<RetiredAgentType, string> = { gemini_cli: 'blue' };

/**
 * Every agent runtime the platform launches, in the order pickers list them — the
 * order and copy of config/agent_runtimes.json, which CI builds the images from.
 */
export const AGENT_RUNTIMES = Object.fromEntries(
  registry.runtimes.map((runtime) => [
    runtime.id,
    {
      label: runtime.label,
      productName: runtime.product_name,
      vendor: runtime.vendor,
      description: runtime.description,
      mantineColor: MANTINE_COLORS[runtime.id as AgentType],
      reasoningEffortNote: runtime.reasoning_effort.note,
    },
  ]),
) as Record<AgentType, AgentRuntime>;

export const AGENT_TYPES = Object.keys(AGENT_RUNTIMES) as AgentType[];

type AgentIdentity = Pick<AgentRuntime, 'label' | 'mantineColor'>;

const RETIRED_AGENTS = Object.fromEntries(
  registry.retired.map((runtime) => [
    runtime.id,
    { label: runtime.label, mantineColor: RETIRED_MANTINE_COLORS[runtime.id as RetiredAgentType] },
  ]),
) as Record<RetiredAgentType, AgentIdentity>;

export const RETIRED_AGENT_TYPES = Object.keys(RETIRED_AGENTS) as RetiredAgentType[];

/** The words AgentCredential::PreflightError::NO_CREDENTIALS refuses the launch with server-side. */
export const NO_AGENT_CREDENTIALS = 'No agent credentials. Connect an agent in Profile settings to run workflows.';

export const AGENT_SELECT_OPTIONS = AGENT_TYPES.map((type) => ({ value: type, label: AGENT_RUNTIMES[type].label }));

/** For filtering past sessions, which may have run on a retired runtime. */
export const AGENT_FILTER_OPTIONS = [
  ...AGENT_SELECT_OPTIONS,
  ...RETIRED_AGENT_TYPES.map((type) => ({ value: type, label: RETIRED_AGENTS[type].label })),
];

export function isAgentType(value: string | null | undefined): value is AgentType {
  return !!value && Object.hasOwn(AGENT_RUNTIMES, value);
}

export function isRetiredAgentType(value: string | null | undefined): value is RetiredAgentType {
  return !!value && Object.hasOwn(RETIRED_AGENTS, value);
}

/** How a session's runtime is shown, retired ones included; undefined for an id the registry never had. */
export function agentIdentity(agentType: string | null | undefined): AgentIdentity | undefined {
  if (isAgentType(agentType)) return AGENT_RUNTIMES[agentType];
  return isRetiredAgentType(agentType) ? RETIRED_AGENTS[agentType] : undefined;
}

/** `claude_code` → `Claude Code`; unknown runtimes fall back to the raw id. */
export function agentLabel(agentType: string | null | undefined): string {
  if (!agentType) return '—';
  return agentIdentity(agentType)?.label ?? agentType;
}

const REASONING_EFFORT_LABELS: Record<string, string> = {
  low: 'Low',
  medium: 'Medium',
  high: 'High',
  xhigh: 'Extra high',
  max: 'Max',
  ultra: 'Ultra',
};

export function reasoningEffortLabel(level: string): string {
  return REASONING_EFFORT_LABELS[level] ?? level;
}
