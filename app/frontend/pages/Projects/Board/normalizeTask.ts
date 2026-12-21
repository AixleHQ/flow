import * as Sentry from '@sentry/react';

import type { Task } from './types';

const reportedTaskIds = new Set<number>();

/** Tags as the UI needs them, whatever shape the payload carried. Tags are free text, so a string is one tag. */
export function toTagList(value: unknown): string[] {
  if (Array.isArray(value)) return value.filter((tag): tag is string => typeof tag === 'string');
  if (typeof value === 'string' && value !== '') return [value];
  return [];
}

// Tags that were not a list once crashed the board card and the task drawer, from a source never
// found: the warning names the task so the next one can be traced, and leaves out the tag values.
function reportMalformedTags(t: Task): void {
  if (t.tags == null || Array.isArray(t.tags) || reportedTaskIds.has(t.id)) return;
  reportedTaskIds.add(t.id);
  Sentry.captureMessage('task.tags is not an array', {
    level: 'warning',
    extra: { taskId: t.id, number: t.number, type: typeof t.tags },
  });
}

export function normalizeTask(t: Task): Task {
  reportMalformedTags(t);
  return {
    ...t,
    title: t.title ?? '',
    tags: toTagList(t.tags),
    archived: t.archived ?? false,
    pendingGates: t.pendingGates ?? [],
    ciGates: t.ciGates ?? [],
    recentWorkflowRuns: t.recentWorkflowRuns ?? [],
    assetsCount: t.assetsCount ?? 0,
    childrenCount: t.childrenCount ?? 0,
    commentsCount: t.commentsCount ?? 0,
  };
}
