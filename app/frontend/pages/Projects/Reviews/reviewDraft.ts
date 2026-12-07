import { type CanvasNote, MAX_NOTES, noteFromDraft } from './canvasMessages';

export interface ReviewDraft {
  notes: CanvasNote[];
  note: string;
}

export const EMPTY_REVIEW_DRAFT: ReviewDraft = { notes: [], note: '' };

export const reviewDraftKey = (userId: number | undefined, reviewId: number) =>
  `flow:review-draft:${userId ?? 'anonymous'}:${reviewId}`;

export function readReviewDraft(key: string): ReviewDraft {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(key) ?? 'null');
    if (typeof saved !== 'object' || saved === null) return EMPTY_REVIEW_DRAFT;
    const { notes, note } = saved as Record<string, unknown>;
    return {
      notes: Array.isArray(notes)
        ? notes
            .map(noteFromDraft)
            .filter((n): n is CanvasNote => n !== null)
            .slice(0, MAX_NOTES)
        : [],
      note: typeof note === 'string' ? note : '',
    };
  } catch {
    return EMPTY_REVIEW_DRAFT;
  }
}

export function writeReviewDraft(key: string, draft: ReviewDraft) {
  try {
    if (draft.notes.length === 0 && !draft.note.trim()) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(draft));
  } catch {
    // Storage is full or turned off: the draft then lives only as long as the tab.
  }
}
