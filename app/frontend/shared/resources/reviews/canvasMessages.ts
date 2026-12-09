import { isNoteLabel, type NoteLabel, quoted } from 'shared/resources/reviews/reviewNotes';

export const MAX_NOTES = 200;
const MAX_TEXT = 4000;
// The server refuses an anchor value longer than this (PageReviewSubmission#valid_note?).
const MAX_ANCHOR_VALUE = 1000;
const ANCHOR_KEYS = ['selector', 'flow_id', 'quote', 'prefix', 'suffix', 'node'] as const;

export type CanvasAnchor = Partial<Record<(typeof ANCHOR_KEYS)[number], string>>;

export interface CanvasNote {
  label: NoteLabel;
  text: string;
  anchor: CanvasAnchor | null;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

const str = (value: unknown, max: number) => (typeof value === 'string' ? value.slice(0, max) : '');

export const needsText = (label: NoteLabel) => label === 'change' || label === 'question';

function anchorFrom(value: unknown): CanvasAnchor | null {
  if (!isRecord(value)) return null;
  const anchor: CanvasAnchor = {};
  for (const key of ANCHOR_KEYS) {
    const part = str(value[key], MAX_ANCHOR_VALUE);
    if (part) anchor[key] = part;
  }
  return anchor.selector || anchor.flow_id || anchor.quote ? anchor : null;
}

/**
 * A review note from what the canvas toolkit posted (pages/internal/assets/canvas/canvas.js), or
 * null for anything else. The frame runs the page's own code, so every field is checked and capped
 * here; the caller has already checked the message's source and origin.
 */
export function noteFromCanvas(data: unknown): CanvasNote | null {
  if (!isRecord(data) || data.type !== 'flow:canvas') return null;

  switch (data.kind) {
    case 'comment': {
      if (!isNoteLabel(data.label)) return null;
      const anchor = anchorFrom(data.anchor);
      const text = str(data.text, MAX_TEXT).trim();
      if (!anchor || (!text && needsText(data.label))) return null;
      return { label: data.label, text, anchor };
    }
    case 'send': {
      const text = str(data.text, MAX_TEXT).trim();
      return text ? { label: 'change', text, anchor: null } : null;
    }
    case 'choose': {
      const option = str(data.option, MAX_ANCHOR_VALUE).trim();
      return option ? { label: 'like', text: `Chose: ${option}`, anchor: null } : null;
    }
    case 'set': {
      const name = str(data.name, MAX_ANCHOR_VALUE).trim();
      if (!name) return null;
      const value = ['string', 'number', 'boolean'].includes(typeof data.value) ? String(data.value) : '';
      return { label: 'change', text: `Set ${name} = ${value}`.slice(0, MAX_TEXT), anchor: null };
    }
    default:
      return null;
  }
}

export function noteFromDraft(value: unknown): CanvasNote | null {
  if (!isRecord(value) || !isNoteLabel(value.label) || typeof value.text !== 'string') return null;
  return { label: value.label, text: str(value.text, MAX_TEXT), anchor: anchorFrom(value.anchor) };
}

export const anchorLabel = (anchor: CanvasAnchor) =>
  anchor.quote ? quoted(anchor.quote) : (anchor.flow_id ?? anchor.selector ?? '');
