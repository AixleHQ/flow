import { Button, Group, Stack, Text, Textarea } from '@mantine/core';
import { useState } from 'react';

import { isIncomplete, MAX_NOTES } from 'shared/resources/reviews/canvasMessages';
import type { NoteDraft } from 'shared/resources/reviews/noteDraft';
import { plural } from 'shared/resources/reviews/reviewNotes';
import { submitCompanyProjectReviewPath } from 'shared/routes';

import { OlderVersionModal } from './OlderVersionModal';
import { type Highlight, NoteEditor, NoteLine, TextButton } from './PageNote';
import classes from './PageScreen.module.css';
import type { ShownReview } from './pageStream';
import { notesParam, postDraft } from './postDraft';
import { noVerdictHint, type Verdict, verdictOutcome } from './reviewOutcome';

const VERDICTS: { value: Verdict; label: string }[] = [
  { value: 'looks_good', label: 'Looks good' },
  { value: 'needs_changes', label: 'Needs changes' },
];

export function PageFinishReview({
  projectId,
  review,
  version,
  latestVersion,
  draft,
  onHighlight,
  onShowVersion,
  onClose,
}: {
  projectId: number;
  review: ShownReview;
  version: number | null;
  latestVersion: number;
  draft: NoteDraft;
  onHighlight: Highlight;
  onShowVersion: (n: number) => void;
  onClose: () => void;
}) {
  const { notes, note, setNote } = draft;
  const [verdict, setVerdict] = useState<Verdict | null>(null);
  const [editing, setEditing] = useState<number | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const canSubmit = (verdict !== null || note.trim() !== '' || notes.length > 0) && !notes.some(isIncomplete);

  const submit = (confirmed: boolean) => {
    if (!canSubmit) return;
    if (!confirmed && verdict !== null && version !== null && version < latestVersion) {
      setConfirming(true);
      return;
    }
    setSubmitting(true);
    postDraft(
      submitCompanyProjectReviewPath(projectId, review.id),
      {
        verdict: verdict ?? 'none',
        note: note.trim(),
        notes: notesParam(notes),
        page_version: version,
        ...(confirmed && { confirm_older_version: true }),
      },
      {
        onSent: () => {
          draft.removeNotes(notes);
          setNote('');
          onClose();
        },
        onFinish: () => {
          setSubmitting(false);
          setConfirming(false);
        },
      },
    );
  };

  return (
    <section className={classes.finish} aria-label="Your review">
      <TextButton onClick={onClose}>‹ Back to discussion</TextButton>
      <Text component="h2" fw={600} size="md" m={0}>
        Your review{notes.length > 0 && ` · ${plural(notes.length, 'note')}`}
      </Text>
      {notes.length > 0 && (
        <Stack gap="sm" component="ul" m={0} p={0} className={classes.list} aria-label="Your notes">
          {notes.map((pending, index) => (
            <li key={pending.key}>
              {editing === pending.key || isIncomplete(pending) ? (
                <NoteEditor
                  note={pending}
                  index={index}
                  draft={draft}
                  onHighlight={onHighlight}
                  onDone={() => setEditing(null)}
                />
              ) : (
                <NoteLine
                  note={pending}
                  onHighlight={onHighlight}
                  action={
                    <TextButton onClick={() => setEditing(pending.key)} label={`Edit note ${index + 1}`}>
                      Edit
                    </TextButton>
                  }
                />
              )}
            </li>
          ))}
        </Stack>
      )}
      {notes.length >= MAX_NOTES && (
        <Text size="xs" c="dimmed">
          A review holds at most {MAX_NOTES} notes; further ones are not added.
        </Text>
      )}
      <Textarea
        label="Overall note"
        size="sm"
        autosize
        minRows={2}
        maxRows={8}
        value={note}
        onChange={(event) => setNote(event.currentTarget.value)}
      />
      <Group grow gap="xs" role="group" aria-label="Verdict">
        {VERDICTS.map(({ value, label }) => (
          <Button
            key={value}
            variant={verdict === value ? 'light' : 'default'}
            size="sm"
            aria-pressed={verdict === value}
            onClick={() => setVerdict((current) => (current === value ? null : value))}
          >
            {label}
          </Button>
        ))}
      </Group>
      <Text size="xs" c="dimmed">
        {verdict ? verdictOutcome(review, verdict) : noVerdictHint(review)}
      </Text>
      <Button
        onClick={() => submit(false)}
        loading={submitting}
        disabled={!canSubmit}
        fullWidth
        style={{ flexShrink: 0 }}
      >
        Submit review
      </Button>
      <OlderVersionModal
        opened={confirming}
        reviewer={null}
        version={version}
        latest={latestVersion}
        action="Submit"
        loading={submitting}
        onConfirm={() => submit(true)}
        onShowLatest={() => {
          setConfirming(false);
          onShowVersion(latestVersion);
        }}
        onClose={() => setConfirming(false)}
      />
    </section>
  );
}
