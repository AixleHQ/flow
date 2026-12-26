import type RunListEntry from 'types/generated/RunListEntry';
import type SessionListEntry from 'types/generated/SessionListEntry';

/**
 * One row of the feed. A run carries its step sessions; a session carries the
 * privacy flag that decides whether the row can be opened at all.
 */
export type ListEntry = (SessionListEntry | RunListEntry) & {
  sessionType?: string;
  finishedAt?: string | null;
  viewable?: boolean;
  completedAt?: string | null;
  executionStartedAt?: string | null;
  stepsCompleted?: number;
  stepsTotal?: number;
  sessions?: SessionListEntry[];
};

// One vocabulary over two state machines — see SessionsRunsFeed::STATUS_FILTERS.
export const STATUS_OPTIONS = [
  { value: 'queued', label: 'Queued' },
  { value: 'running', label: 'Running' },
  { value: 'completed', label: 'Completed' },
  { value: 'failed', label: 'Failed' },
  { value: 'cancelled', label: 'Cancelled' },
  { value: 'suspended', label: 'Suspended' },
  { value: 'pending', label: 'Pending' },
];

export function entryKey(entry: ListEntry): string {
  return `${entry.kind}-${entry.id}`;
}
