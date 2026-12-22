import { ActionIcon, Button, Group, NativeSelect, Stack, Text, Textarea, UnstyledButton } from '@mantine/core';
import { IconX } from '@tabler/icons-react';

import { anchorLabel, type CanvasAnchor, type CanvasNote, needsText } from './canvasMessages';
import type { PendingNote } from './noteDraft';
import classes from './PendingNotes.module.css';
import { isNoteLabel, NOTE_LABEL_ORDER, NOTE_LABELS } from './reviewNotes';

const LABEL_OPTIONS = NOTE_LABEL_ORDER.map((label) => ({ value: label, label: NOTE_LABELS[label].action }));

export function PendingNotes({
  notes,
  noun,
  label,
  onChange,
  onRemove,
  onHighlight,
  onSend,
  sending = false,
}: {
  notes: PendingNote[];
  noun: 'note' | 'comment';
  label: string;
  onChange: (key: number, change: Partial<CanvasNote>) => void;
  onRemove: (key: number) => void;
  onHighlight: (anchor: CanvasAnchor) => void;
  /** Sends one note on its own; the others stay. */
  onSend?: (note: PendingNote) => void;
  sending?: boolean;
}) {
  const Noun = noun === 'note' ? 'Note' : 'Comment';

  return (
    <Stack gap="xs" role="list" aria-label={label}>
      {notes.map((note, index) => {
        const missingText = needsText(note.label) && !note.text.trim();
        return (
          <div key={note.key} role="listitem" className={classes.note}>
            <Group gap="xs" wrap="nowrap" align="center">
              <NativeSelect
                aria-label={`Kind of ${noun} ${index + 1}`}
                size="xs"
                data={LABEL_OPTIONS}
                value={note.label}
                onChange={(event) => {
                  const value = event.currentTarget.value;
                  if (isNoteLabel(value)) onChange(note.key, { label: value });
                }}
                w={130}
              />
              <div style={{ flex: 1, minWidth: 0 }}>
                {note.anchor && (
                  <UnstyledButton
                    onClick={() => note.anchor && onHighlight(note.anchor)}
                    aria-label={`Show ${noun} ${index + 1} on the page`}
                    maw="100%"
                  >
                    <Text size="xs" c="var(--app-primary)" lineClamp={2} ta="left">
                      {anchorLabel(note.anchor)}
                    </Text>
                  </UnstyledButton>
                )}
              </div>
              <ActionIcon
                variant="subtle"
                color="gray"
                size="sm"
                aria-label={`Remove ${noun} ${index + 1}`}
                onClick={() => onRemove(note.key)}
              >
                <IconX size={14} />
              </ActionIcon>
            </Group>
            <Textarea
              mt={6}
              aria-label={`${Noun} ${index + 1}`}
              size="xs"
              autosize
              minRows={1}
              maxRows={5}
              value={note.text}
              error={missingText ? 'Say what to change or ask' : undefined}
              onChange={(event) => onChange(note.key, { text: event.currentTarget.value })}
            />
            {onSend && (
              <Group justify="flex-end" mt={4}>
                <Button
                  variant="subtle"
                  size="compact-xs"
                  aria-label={`Send ${noun} ${index + 1} now`}
                  title={`Send this ${noun} alone; the others stay here`}
                  disabled={missingText || sending}
                  onClick={() => onSend(note)}
                >
                  Send now
                </Button>
              </Group>
            )}
          </div>
        );
      })}
    </Stack>
  );
}
