import type { PageReviewSubmission } from '@/types/generated';

import { isNoteLabel, type NoteLabel, quoted } from 'shared/resources/reviews/reviewNotes';

export const MAX_NOTES = 200;
const MAX_TEXT = 4000;
// The server refuses an anchor value longer than this (PageReviewSubmission#valid_note?).
const MAX_ANCHOR_VALUE = 1000;
// `file` is set by Flow, not the frame: the page's document the note was made on.
const ANCHOR_KEYS = ['selector', 'flow_id', 'quote', 'prefix', 'suffix', 'node', 'file'] as const;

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

export const isIncomplete = (note: CanvasNote) => needsText(note.label) && !note.text.trim();

function anchorFrom(value: unknown, { trusted }: { trusted: boolean }): CanvasAnchor | null {
  if (!isRecord(value)) return null;
  const anchor: CanvasAnchor = {};
  for (const key of ANCHOR_KEYS) {
    if (key === 'file' && !trusted) continue;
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
      const anchor = anchorFrom(data.anchor, { trusted: false });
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
  return { label: value.label, text: str(value.text, MAX_TEXT), anchor: anchorFrom(value.anchor, { trusted: true }) };
}

/** A note the server stores, in the shape the canvas knows places by. */
export function noteFromServer(note: PageReviewSubmission['notes'][number]): CanvasNote {
  const { flowId, ...rest } = note.anchor ?? {};
  return {
    label: note.label,
    text: note.text ?? '',
    anchor: anchorFrom({ ...rest, flow_id: flowId }, { trusted: true }),
  };
}

const fileName = (path: string) => path.split('/').pop() ?? path;

export const anchorLabel = (anchor: CanvasAnchor) => {
  const place = anchor.quote ? quoted(anchor.quote) : (anchor.flow_id ?? anchor.selector ?? '');
  return anchor.file ? `${fileName(anchor.file)}: ${place}` : place;
};

export type FrameEvent =
  | { kind: 'info'; annotations: boolean; revealed: boolean }
  | { kind: 'open'; url: string; external: boolean }
  | { kind: 'show'; file: string };

/**
 * What the canvas toolkit tells its frame besides notes: whether the page marks annotations
 * (`data-flow-annotation`), a link the person followed that the sandboxed frame cannot open, and
 * one of the page's documents to show. A web link anywhere but `flowOrigin` is `external`.
 */
export function frameEventFrom(data: unknown, flowOrigin: string): FrameEvent | null {
  if (!isRecord(data) || data.type !== 'flow:canvas') return null;
  if (data.kind === 'info') {
    return { kind: 'info', annotations: data.annotations === true, revealed: data.revealed === true };
  }
  if (data.kind === 'show') {
    const file = str(data.file, MAX_ANCHOR_VALUE);
    return file.startsWith('documents/') ? { kind: 'show', file } : null;
  }
  if (data.kind !== 'open' || typeof data.url !== 'string') return null;
  try {
    const url = new URL(data.url);
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return null;
    return { kind: 'open', url: url.href, external: url.origin !== flowOrigin };
  } catch {
    return null;
  }
}
