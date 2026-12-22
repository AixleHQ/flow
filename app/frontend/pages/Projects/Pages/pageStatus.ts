import type { Page } from '@/types/generated';

import { plural } from 'shared/resources/reviews/reviewNotes';
import type { StatusTone } from 'shared/ui/StatusBadge';

import { isExpired } from './pageExpiry';

export interface SetupStep {
  id: number;
  name: string;
  workflowName: string;
  workflowId: number;
}

const CHAT_STATUS: Record<Page['chatStatus'], { label: string; tone: StatusTone }> = {
  none: { label: 'Not started', tone: 'neutral' },
  starting: { label: 'Starting', tone: 'running' },
  ready: { label: 'Ready', tone: 'success' },
  working: { label: 'Working', tone: 'running' },
  suspended: { label: 'Suspended', tone: 'warning' },
  waking: { label: 'Waking up', tone: 'running' },
  paused: { label: 'Paused', tone: 'warning' },
};

export function chatStatus(page: Page): { label: string; tone: StatusTone } {
  if (page.chatStatus === 'paused') return CHAT_STATUS.paused;
  if (!page.chatEnabled) return { label: 'Chat off', tone: 'neutral' };
  const status = CHAT_STATUS[page.chatStatus] ?? CHAT_STATUS.none;
  return page.waiting > 0 ? { ...status, label: `${status.label} · ${page.waiting} waiting` } : status;
}

// What the agent is doing about the conversation, in the words the page's own chat uses
// (`agentLine` in pages/internal/assets/static/shell.js).
export function chatActivity(page: Page): string | null {
  if (!page.live || !page.chatEnabled) return null;
  switch (page.chatStatus) {
    case 'none':
      return 'Your first message starts the agent.';
    case 'starting':
      return 'The agent is starting…';
    case 'waking':
      return 'The agent is waking up…';
    case 'suspended':
      return 'Agent asleep. Your message wakes it.';
    case 'working':
      return page.waiting > 0
        ? `The agent is working… ${plural(page.waiting, 'message')} waiting.`
        : 'The agent is working…';
    case 'ready':
      if (page.waiting > 0) return 'The agent is about to read your message…';
      return `Agent ready.${page.latestVersion > 0 ? ' A change you ask for here is made right away.' : ''}`;
    default:
      return null;
  }
}

export function pageState(page: Page, now: Date = new Date()): { label: string; tone: StatusTone } {
  if (page.takenDownAt) return { label: 'Taken down', tone: 'danger' };
  if (page.state === 'off') return { label: 'Disabled', tone: 'neutral' };
  if (isExpired(page.expiresAt, now)) return { label: 'Expired', tone: 'neutral' };
  if (page.state === 'paused') return { label: 'Paused', tone: 'warning' };
  return { label: 'Live', tone: 'success' };
}

export const RUNNING_STATUSES: Page['chatStatus'][] = ['starting', 'ready', 'working'];

export const SETUP_STEP_HINT =
  'Optional. The page agent takes its agent, instructions, tools and skills from this workflow step, read at every start; the step itself does not run. Without one the agent has only the brief and the page.';

export function stepOptions(steps: SetupStep[]) {
  const groups = new Map<number, { group: string; items: { value: string; label: string }[] }>();
  for (const step of steps) {
    const entry = groups.get(step.workflowId) ?? { group: step.workflowName, items: [] };
    entry.items.push({ value: String(step.id), label: step.name });
    groups.set(step.workflowId, entry);
  }
  return [...groups.values()];
}
