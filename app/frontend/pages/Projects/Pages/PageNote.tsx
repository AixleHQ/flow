import { Group, NativeSelect, Stack, Text, Textarea, UnstyledButton } from '@mantine/core';
import type { ReactNode } from 'react';

import { anchorLabel, type CanvasAnchor, type CanvasNote, isIncomplete } from 'shared/resources/reviews/canvasMessages';
import type { NoteDraft, PendingNote } from 'shared/resources/reviews/noteDraft';
import { isNoteLabel, NOTE_LABEL_ORDER, NOTE_LABELS } from 'shared/resources/reviews/reviewNotes';
import { StatusBadge } from 'shared/ui/StatusBadge';

import classes from './PageScreen.module.css';

const LABEL_OPTIONS = NOTE_LABEL_ORDER.map((label) => ({ value: label, label: NOTE_LABELS[label].name }));

export type Highlight = (anchor: CanvasAnchor) => void;

export function TextButton({
  onClick,
  label,
  disabled,
  children,
}: {
  onClick: () => void;
  label?: string;
  disabled?: boolean;
  children: ReactNode;
}) {
  return (
    <UnstyledButton onClick={onClick} aria-label={label} disabled={disabled} className={classes.textButton}>
      {children}
    </UnstyledButton>
  );
}

export function PlaceButton({ anchor, onHighlight }: { anchor: CanvasAnchor; onHighlight: Highlight }) {
  const place = anchorLabel(anchor);
  return (
    <UnstyledButton
      onClick={() => onHighlight(anchor)}
      aria-label={`Show ${place} on the page`}
      className={classes.place}
    >
      {place}
    </UnstyledButton>
  );
}

export const NoteText = ({ children }: { children: string }) => (
  <Text size="sm" className={classes.noteText}>
    {children}
  </Text>
);

export function NoteLine({
  note,
  onHighlight,
  action,
}: {
  note: CanvasNote;
  onHighlight: Highlight;
  action?: ReactNode;
}) {
  const kind = NOTE_LABELS[note.label];
  return (
    <Group gap={8} wrap="nowrap" align="flex-start">
      <StatusBadge tone={kind.tone} style={{ flexShrink: 0 }}>
        {kind.name}
      </StatusBadge>
      <Stack gap={2} style={{ flex: 1, minWidth: 0 }}>
        {note.anchor && <PlaceButton anchor={note.anchor} onHighlight={onHighlight} />}
        {note.text && <NoteText>{note.text}</NoteText>}
      </Stack>
      {action}
    </Group>
  );
}

export function NoteEditor({
  note,
  index,
  draft,
  onHighlight,
  onDone,
}: {
  note: PendingNote;
  index: number;
  draft: NoteDraft;
  onHighlight: Highlight;
  onDone: () => void;
}) {
  return (
    <Stack gap={6}>
      {note.anchor && <PlaceButton anchor={note.anchor} onHighlight={onHighlight} />}
      <NativeSelect
        aria-label={`Kind of note ${index + 1}`}
        size="xs"
        data={LABEL_OPTIONS}
        value={note.label}
        onChange={(event) => {
          const label = event.currentTarget.value;
          if (isNoteLabel(label)) draft.changeNote(note.key, { label });
        }}
      />
      <Textarea
        aria-label={`Note ${index + 1}`}
        size="sm"
        autosize
        minRows={2}
        maxRows={6}
        value={note.text}
        error={isIncomplete(note) ? 'Say what to change or ask' : undefined}
        onChange={(event) => draft.changeNote(note.key, { text: event.currentTarget.value })}
      />
      <Group gap="md">
        <TextButton onClick={onDone}>Done</TextButton>
        <TextButton onClick={() => draft.removeNotes([note])} label={`Remove note ${index + 1}`}>
          Remove
        </TextButton>
      </Group>
    </Stack>
  );
}
