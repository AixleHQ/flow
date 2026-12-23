import type { PageMessage, PageReview, PageReviewSubmission } from '@/types/generated';

import { type CanvasAnchor, type CanvasNote, noteFromServer } from 'shared/resources/reviews/canvasMessages';
import { NOTE_LABELS, type NoteLabel } from 'shared/resources/reviews/reviewNotes';

export type ShownReview = PageReview & { submissions: PageReviewSubmission[] };

export interface MessageThread {
  kind: 'thread';
  key: string;
  at: string;
  message: PageMessage;
  notes: CanvasNote[];
  replies: PageMessage[];
  answered: boolean;
}

export type StreamItem =
  | MessageThread
  | { kind: 'message'; key: string; at: string; message: PageMessage }
  | { kind: 'submission'; key: string; at: string; review: ShownReview; submission: PageReviewSubmission }
  | { kind: 'closure'; key: string; at: string; review: ShownReview };

/**
 * Everything said about a page in the order it was said: messages, each comment with the answers
 * under it, reviews people submitted, and where a review closed.
 */
export function pageStream(messages: PageMessage[], reviews: ShownReview[]): StreamItem[] {
  const items: StreamItem[] = [];
  const threads = new Map<number, MessageThread>();
  const isAgent = (m: PageMessage) => m.role === 'agent';
  // An agent that answers everything at once names no message: its reply counts for all before it.
  const lastGeneralAnswer = Math.max(0, ...messages.filter((m) => isAgent(m) && m.replyToN === null).map((m) => m.n));

  for (const message of messages) {
    const parent = message.replyToN === null ? undefined : threads.get(message.replyToN);
    if (parent) {
      parent.replies.push(message);
      parent.answered ||= isAgent(message);
    } else if (message.notes.length > 0) {
      const thread: MessageThread = {
        kind: 'thread',
        key: `m${message.id}`,
        at: message.createdAt,
        message,
        notes: message.notes.map(noteFromServer),
        replies: [],
        answered: lastGeneralAnswer > message.n,
      };
      threads.set(message.n, thread);
      items.push(thread);
    } else {
      items.push({ kind: 'message', key: `m${message.id}`, at: message.createdAt, message });
    }
  }
  for (const review of reviews) {
    for (const submission of review.submissions) {
      items.push({ kind: 'submission', key: `s${submission.id}`, at: submission.createdAt, review, submission });
    }
    if (review.closedAt) items.push({ kind: 'closure', key: `c${review.id}`, at: review.closedAt, review });
  }
  return items.sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

export interface CanvasMark {
  anchor: CanvasAnchor;
  label: NoteLabel;
  text: string;
}

/**
 * The places to mark on one view of one version. The frame runs the page's own code, so a mark
 * carries a place and a kind, never what somebody wrote.
 */
export function canvasMarks(
  stream: StreamItem[],
  pending: CanvasNote[],
  { version, file }: { version: number | null; file: string | null },
): CanvasMark[] {
  const marks: CanvasMark[] = [];
  const mark = ({ anchor, label }: CanvasNote, text: string = NOTE_LABELS[label].name) => {
    if (!anchor || (anchor.file ?? null) !== file) return;
    const { selector, flow_id, quote } = anchor;
    marks.push({ anchor: { selector, flow_id, quote }, label, text });
  };
  for (const item of stream) {
    if (item.kind === 'thread' && item.message.canvasVersion === version) {
      item.notes
        .filter((n) => n.label === 'question')
        .forEach((n) => mark(n, item.answered ? 'Answered' : NOTE_LABELS.question.name));
    }
    if (item.kind === 'submission' && item.submission.pageVersion === version) {
      item.submission.notes.map(noteFromServer).forEach((n) => mark(n));
    }
  }
  pending.forEach((n) => mark(n));
  return marks;
}
