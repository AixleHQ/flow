import type { PageReview } from '@/types/generated';

export type Verdict = 'looks_good' | 'needs_changes';

export const holdsTask = (review: PageReview) => review.gated && review.boardTaskNumber !== null;

/** What a member's verdict does: it closes the review, and moves the task the review holds. */
export function verdictOutcome(review: PageReview, verdict: Verdict): string {
  if (review.mode === 'interactive') return 'Closes the review. The session that asked gets your feedback.';
  if (!holdsTask(review)) return 'Closes the review. It holds no task.';
  const task = `task #${review.boardTaskNumber}`;
  if (!review.onPass && !review.onFail) return `Closes the review and runs the workflow of ${task} again.`;
  const column = verdict === 'looks_good' ? review.onPass : review.onFail;
  return column
    ? `Closes the review and moves ${task} to ${column}.`
    : `Closes the review and runs ${task}'s column again.`;
}

export function noVerdictHint(review: PageReview): string {
  return review.mode === 'interactive'
    ? 'The session that asked gets your notes. The review closes on a verdict, not on notes alone.'
    : 'Notes alone do not close the review: a verdict does.';
}

export function closedLine(review: PageReview): string {
  if (review.closedReason === 'session_ended') return 'Closed when the session that asked ended';
  return review.closedByName ? `${review.closedByName} closed the review` : 'The review is closed';
}

/** What works on the feedback of the review closed last; null once a newer version is out. */
export interface ReviewWork {
  runId: number | null;
  sessionId: number | null;
  taskColumn: string | null;
}

export const isAtWork = (work: ReviewWork | null) => work !== null && (work.runId !== null || work.sessionId !== null);
