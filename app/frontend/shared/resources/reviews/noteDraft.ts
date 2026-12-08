import { useCallback, useEffect, useRef, useState } from 'react';

import { type CanvasNote, MAX_NOTES, noteFromDraft } from './canvasMessages';

export type PendingNote = CanvasNote & { key: number };

interface StoredDraft {
  notes: CanvasNote[];
  note: string;
}

const EMPTY: StoredDraft = { notes: [], note: '' };

export const reviewDraftKey = (userId: number | undefined, reviewId: number) =>
  `flow:review-draft:${userId ?? 'anonymous'}:${reviewId}`;

export const chatDraftKey = (userId: number | undefined, pageId: number) =>
  `flow:chat-draft:${userId ?? 'anonymous'}:${pageId}`;

function readDraft(key: string): StoredDraft {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(key) ?? 'null');
    if (typeof saved !== 'object' || saved === null) return EMPTY;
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
    return EMPTY;
  }
}

function writeDraft(key: string, draft: StoredDraft) {
  try {
    if (draft.notes.length === 0 && !draft.note.trim()) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(draft));
  } catch {
    // Storage is full or turned off: the draft then lives only as long as the tab.
  }
}

/**
 * Notes a person collects from the canvas and the text they write beside them, kept in this
 * browser until they send them, so a reload loses nothing. While `active` the draft is read and
 * kept; `discard` drops it (the review it was for has closed).
 */
export function useNoteDraft(
  key: string,
  { active, discard = false, max = MAX_NOTES }: { active: boolean; discard?: boolean; max?: number },
) {
  const [initial] = useState(() => (active ? readDraft(key) : EMPTY));
  const nextKey = useRef(initial.notes.length);
  const [notes, setNotes] = useState<PendingNote[]>(() => initial.notes.map((n, i) => ({ ...n, key: i + 1 })));
  const [note, setNote] = useState(initial.note);

  useEffect(() => {
    if (discard) writeDraft(key, EMPTY);
    else if (active)
      writeDraft(key, { notes: notes.map(({ label, text, anchor }) => ({ label, text, anchor })), note });
  }, [key, active, discard, notes, note]);

  const addNote = useCallback(
    (proposed: CanvasNote) => {
      nextKey.current += 1;
      const added = { ...proposed, key: nextKey.current };
      setNotes((current) => (current.length >= max ? current : [...current, added]));
    },
    [max],
  );
  const changeNote = useCallback(
    (noteKey: number, change: Partial<CanvasNote>) =>
      setNotes((current) => current.map((n) => (n.key === noteKey ? { ...n, ...change } : n))),
    [],
  );
  const removeNote = useCallback(
    (noteKey: number) => setNotes((current) => current.filter((n) => n.key !== noteKey)),
    [],
  );
  const clear = useCallback(() => {
    setNotes([]);
    setNote('');
  }, []);

  return { notes, note, setNote, addNote, changeNote, removeNote, clear };
}
