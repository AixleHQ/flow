import { useCallback, useEffect, useRef, useState } from 'react';

import { type CanvasNote, MAX_NOTES, noteFromDraft } from './canvasMessages';

export type PendingNote = CanvasNote & { key: number };

interface StoredDraft {
  notes: CanvasNote[];
  note: string;
  message: string;
}

const EMPTY: StoredDraft = { notes: [], note: '', message: '' };

export const pageDraftKey = (userId: number | undefined, pageId: number) =>
  `flow:page-draft:${userId ?? 'anonymous'}:${pageId}`;

const str = (value: unknown) => (typeof value === 'string' ? value : '');

function readDraft(key: string): StoredDraft {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(key) ?? 'null');
    if (typeof saved !== 'object' || saved === null) return EMPTY;
    const { notes, note, message } = saved as Record<string, unknown>;
    return {
      notes: Array.isArray(notes)
        ? notes
            .map(noteFromDraft)
            .filter((n): n is CanvasNote => n !== null)
            .slice(0, MAX_NOTES)
        : [],
      note: str(note),
      message: str(message),
    };
  } catch {
    return EMPTY;
  }
}

function writeDraft(key: string, draft: StoredDraft) {
  try {
    if (draft.notes.length === 0 && !draft.note.trim() && !draft.message.trim()) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(draft));
  } catch {
    // Storage is full or turned off: the draft then lives only as long as the tab.
  }
}

/**
 * What a person has not sent from a page yet, kept in this browser so a reload loses nothing:
 * the notes they collected on it, the overall note of their review and the message to its agent.
 * One draft for the page, so a review that opens or closes meanwhile takes no notes with it.
 */
export function useNoteDraft(key: string, { active }: { active: boolean }) {
  const [initial] = useState(() => (active ? readDraft(key) : EMPTY));
  const nextKey = useRef(initial.notes.length);
  const [notes, setNotes] = useState<PendingNote[]>(() => initial.notes.map((n, i) => ({ ...n, key: i + 1 })));
  const [note, setNote] = useState(initial.note);
  const [message, setMessage] = useState(initial.message);

  useEffect(() => {
    if (!active) return;
    writeDraft(key, { notes: notes.map(({ label, text, anchor }) => ({ label, text, anchor })), note, message });
  }, [key, active, notes, note, message]);

  const addNote = useCallback((proposed: CanvasNote) => {
    nextKey.current += 1;
    const added = { ...proposed, key: nextKey.current };
    setNotes((current) => (current.length >= MAX_NOTES ? current : [...current, added]));
  }, []);
  const changeNote = useCallback(
    (noteKey: number, change: Partial<CanvasNote>) =>
      setNotes((current) => current.map((n) => (n.key === noteKey ? { ...n, ...change } : n))),
    [],
  );
  // Only what was sent: the person may have added a note while it was on its way.
  const removeNotes = useCallback(
    (sent: PendingNote[]) => setNotes((current) => current.filter((n) => !sent.some((s) => s.key === n.key))),
    [],
  );

  return { notes, note, setNote, message, setMessage, addNote, changeNote, removeNotes };
}

export type NoteDraft = ReturnType<typeof useNoteDraft>;
