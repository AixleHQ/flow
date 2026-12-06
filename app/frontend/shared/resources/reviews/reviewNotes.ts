import type { PageReviewSubmission } from '@/types/generated';

import type { StatusTone } from 'shared/ui/StatusBadge';

export type NoteLabel = PageReviewSubmission['notes'][number]['label'];

export const NOTE_LABEL_ORDER: NoteLabel[] = ['change', 'remove', 'question', 'like'];

export const NOTE_LABELS: Record<NoteLabel, { group: string; action: string }> = {
  change: { group: 'Change', action: 'Change this' },
  remove: { group: 'Remove', action: 'Remove' },
  question: { group: 'Questions', action: 'Explain' },
  like: { group: 'Keep', action: 'Keep this' },
};

export const isNoteLabel = (value: unknown): value is NoteLabel =>
  typeof value === 'string' && (NOTE_LABEL_ORDER as string[]).includes(value);

export const SUBMISSION_VERDICTS: Record<string, { label: string; tone: StatusTone }> = {
  looks_good: { label: 'Looks good', tone: 'success' },
  needs_changes: { label: 'Needs changes', tone: 'warning' },
  none: { label: 'No verdict', tone: 'neutral' },
};

export const REVIEW_VERDICTS: Record<string, { label: string; tone: StatusTone }> = {
  approved: { label: 'Approved', tone: 'success' },
  changes_requested: { label: 'Changes requested', tone: 'warning' },
};

// A quote picked from the page often carries its own quotation marks (a testimonial).
export const quoted = (text: string) => (/^["'“‘«„]/.test(text) ? text : `“${text}”`);

export const plural = (count: number, word: string) => `${count} ${word}${count === 1 ? '' : 's'}`;
