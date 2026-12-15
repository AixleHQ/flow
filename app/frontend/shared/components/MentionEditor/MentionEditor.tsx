import { Annotation, EditorState } from '@codemirror/state';
import { EditorView, placeholder as placeholderExtension } from '@codemirror/view';
import { type CSSProperties, useEffect, useLayoutEffect, useRef } from 'react';

import { type MentionCandidate, mentionExtensions, type MentionKeys, setMentionCandidates } from './mentionExtensions';

export type { MentionCandidate } from './mentionExtensions';

interface MentionEditorProps {
  /** The stored text, mention tokens included. */
  value: string;
  onChange: (value: string) => void;
  /** Who `@` offers. */
  candidates: readonly MentionCandidate[];
  ariaLabel: string;
  placeholder?: string;
  /** ⌘/Ctrl+Enter. */
  onSubmit?: () => void;
  /** Escape while no list is open. */
  onCancel?: () => void;
  minRows?: number;
  /** null lets the field grow without an inner scrollbar. */
  maxRows?: number | null;
  autoFocus?: boolean;
}

// 13px text at line-height 1.6, plus the content's 8px top and bottom padding.
const LINE_PX = 13 * 1.6;
const rowsHeight = (rows: number) => `${Math.round(rows * LINE_PX + 16)}px`;

// Marks the transactions that copy a new `value` prop in, so they are not echoed back to onChange.
const external = Annotation.define<boolean>();

/**
 * A comment field where `@` offers people and teams. The document is the stored text: a picked
 * mention is written as its token (`@[Ana Ruiz](user:12)`) and drawn as a pill, so what is saved is
 * what the field holds.
 */
export function MentionEditor({
  value,
  onChange,
  candidates,
  ariaLabel,
  placeholder,
  onSubmit,
  onCancel,
  minRows = 2,
  maxRows = null,
  autoFocus = false,
}: MentionEditorProps) {
  const hostRef = useRef<HTMLDivElement>(null);
  const viewRef = useRef<EditorView | null>(null);
  const onChangeRef = useRef(onChange);
  const keysRef = useRef<MentionKeys>({ onSubmit, onCancel });
  const initial = useRef({ value, placeholder, ariaLabel, autoFocus });

  useLayoutEffect(() => {
    onChangeRef.current = onChange;
    keysRef.current = { onSubmit, onCancel };
  });

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    const { value: doc, placeholder: hint, ariaLabel: label, autoFocus: focus } = initial.current;
    const view = new EditorView({
      parent: host,
      state: EditorState.create({
        doc,
        extensions: [
          mentionExtensions(keysRef),
          hint ? placeholderExtension(hint) : [],
          EditorView.contentAttributes.of({ 'aria-label': label, 'aria-multiline': 'true' }),
          EditorView.updateListener.of((update) => {
            if (!update.docChanged) return;
            if (update.transactions.some((tr) => tr.annotation(external))) return;
            onChangeRef.current(update.state.doc.toString());
          }),
        ],
      }),
    });
    viewRef.current = view;
    if (focus) view.focus();
    return () => {
      view.destroy();
      viewRef.current = null;
    };
  }, []);

  useEffect(() => {
    const view = viewRef.current;
    if (!view) return;
    const current = view.state.doc.toString();
    if (current === value) return;
    view.dispatch({ changes: { from: 0, to: current.length, insert: value }, annotations: external.of(true) });
  }, [value]);

  useEffect(() => {
    viewRef.current?.dispatch({ effects: setMentionCandidates.of(candidates) });
  }, [candidates]);

  const style = {
    '--mention-editor-min-height': rowsHeight(minRows),
    '--mention-editor-max-height': maxRows == null ? 'none' : rowsHeight(maxRows),
  } as CSSProperties;

  return <div ref={hostRef} style={style} />;
}
