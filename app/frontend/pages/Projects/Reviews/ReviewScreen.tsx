import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Anchor,
  Badge,
  Button,
  Group,
  NativeSelect,
  Radio,
  Stack,
  Text,
  Textarea,
  Title,
  UnstyledButton,
} from '@mantine/core';
import { IconBrowser, IconChevronLeft, IconRotateClockwise, IconX } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type { PageReview, PageReviewSubmission, Project } from '@/types/generated';

import { frameableCanvasUrl } from 'shared/lib/canvasFrame';
import { formatDateMedium } from 'shared/lib/formatDate';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import {
  isNoteLabel,
  NOTE_LABEL_ORDER,
  NOTE_LABELS,
  plural,
  REVIEW_VERDICTS,
} from 'shared/resources/reviews/reviewNotes';
import { ReviewSubmissionList } from 'shared/resources/reviews/ReviewSubmissionList';
import {
  companyProjectBoardPath,
  companyProjectPagePath,
  companyProjectReviewPath,
  companyProjectReviewsPath,
  companyProjectWorkflowRunPath,
  reopenCompanyProjectReviewPath,
  submitCompanyProjectReviewPath,
} from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { persistentProjectLayoutNoPadding, setPageLayout } from '../ProjectLayout';

import {
  anchorLabel,
  type CanvasAnchor,
  type CanvasNote,
  MAX_NOTES,
  needsText,
  noteFromCanvas,
} from './canvasMessages';
import { EMPTY_REVIEW_DRAFT, readReviewDraft, reviewDraftKey, writeReviewDraft } from './reviewDraft';
import classes from './ReviewScreen.module.css';

interface Props extends SharedProps {
  project: Project;
  review: PageReview;
  submissions: PageReviewSubmission[];
  earlier: PageReview[];
  canvasUrl: string | null;
  canvasOrigin: string;
  pageId: number;
  canClose: boolean;
  cableStream: string;
}

type Verdict = 'looks_good' | 'needs_changes' | 'none';
type PendingNote = CanvasNote & { key: number };

const LIVE_PROPS = ['review', 'submissions', 'earlier', 'can_close'];
const LABEL_OPTIONS = NOTE_LABEL_ORDER.map((label) => ({ value: label, label: NOTE_LABELS[label].action }));

function PendingNotes({
  notes,
  onChange,
  onRemove,
  onHighlight,
}: {
  notes: PendingNote[];
  onChange: (key: number, change: Partial<CanvasNote>) => void;
  onRemove: (key: number) => void;
  onHighlight: (anchor: CanvasAnchor) => void;
}) {
  if (notes.length === 0) {
    return (
      <Text size="sm" c="dimmed">
        Click anything on the page to comment on it. Your notes wait here until you submit.
      </Text>
    );
  }

  return (
    <Stack gap="xs" role="list" aria-label="Your notes">
      {notes.map((note, index) => {
        const missingText = needsText(note.label) && !note.text.trim();
        return (
          <div key={note.key} role="listitem" className={classes.note}>
            <Group gap="xs" wrap="nowrap" align="center">
              <NativeSelect
                aria-label={`Kind of note ${index + 1}`}
                size="xs"
                data={LABEL_OPTIONS}
                value={note.label}
                onChange={(event) => {
                  const label = event.currentTarget.value;
                  if (isNoteLabel(label)) onChange(note.key, { label });
                }}
                w={130}
              />
              <div style={{ flex: 1, minWidth: 0 }}>
                {note.anchor && (
                  <UnstyledButton
                    onClick={() => note.anchor && onHighlight(note.anchor)}
                    aria-label={`Show note ${index + 1} on the page`}
                    maw="100%"
                  >
                    <Text size="xs" c="var(--app-primary)" truncate>
                      {anchorLabel(note.anchor)}
                    </Text>
                  </UnstyledButton>
                )}
              </div>
              <ActionIcon
                variant="subtle"
                color="gray"
                size="sm"
                aria-label={`Remove note ${index + 1}`}
                onClick={() => onRemove(note.key)}
              >
                <IconX size={14} />
              </ActionIcon>
            </Group>
            <Textarea
              mt={6}
              aria-label={`Note ${index + 1}`}
              size="xs"
              autosize
              minRows={1}
              maxRows={5}
              value={note.text}
              error={missingText ? 'Say what to change or ask' : undefined}
              onChange={(event) => onChange(note.key, { text: event.currentTarget.value })}
            />
          </div>
        );
      })}
    </Stack>
  );
}

function summary(notes: PendingNote[]) {
  return NOTE_LABEL_ORDER.map((label) => {
    const count = notes.filter((note) => note.label === label).length;
    return count ? `${NOTE_LABELS[label].group} ${count}` : null;
  })
    .filter(Boolean)
    .join(' · ');
}

const ReviewScreen = () => {
  const { project, currentUser, review, submissions, earlier, canvasUrl, canvasOrigin, pageId, canClose, cableStream } =
    usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const iframeRef = useRef<HTMLIFrameElement>(null);
  const isOpen = review.state === 'open';
  const accepting = isOpen && canExecute;
  const draftKey = reviewDraftKey(currentUser?.id, review.id);
  const [draft] = useState(() => (accepting ? readReviewDraft(draftKey) : EMPTY_REVIEW_DRAFT));
  const nextKey = useRef(draft.notes.length);
  const [notes, setNotes] = useState<PendingNote[]>(() => draft.notes.map((n, i) => ({ ...n, key: i + 1 })));
  const [verdict, setVerdict] = useState<Verdict>('none');
  const [note, setNote] = useState(draft.note);
  const [submitting, setSubmitting] = useState(false);
  const frameUrl = frameableCanvasUrl(canvasUrl, canvasOrigin);

  useInertiaCableStream(cableStream, { only: LIVE_PROPS });

  useEffect(() => {
    if (!isOpen) writeReviewDraft(draftKey, EMPTY_REVIEW_DRAFT);
    else if (canExecute)
      writeReviewDraft(draftKey, { notes: notes.map(({ label, text, anchor }) => ({ label, text, anchor })), note });
  }, [draftKey, isOpen, canExecute, notes, note]);

  useEffect(() => {
    if (!accepting) return;
    const onMessage = (event: MessageEvent) => {
      const frame = iframeRef.current?.contentWindow;
      if (!frame || event.source !== frame || event.origin !== canvasOrigin) return;
      const proposed = noteFromCanvas(event.data);
      if (!proposed) return;
      nextKey.current += 1;
      const key = nextKey.current;
      setNotes((current) => (current.length >= MAX_NOTES ? current : [...current, { ...proposed, key }]));
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [accepting, canvasOrigin]);

  const postToCanvas = (message: object) => iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin);

  const changeNote = (key: number, change: Partial<CanvasNote>) =>
    setNotes((current) => current.map((n) => (n.key === key ? { ...n, ...change } : n)));
  const removeNote = (key: number) => setNotes((current) => current.filter((n) => n.key !== key));

  const incomplete = notes.some((n) => needsText(n.label) && !n.text.trim());
  const hasContent = verdict !== 'none' || note.trim() !== '' || notes.length > 0;

  const submit = () => {
    if (!accepting || !hasContent || incomplete) return;
    setSubmitting(true);
    router.post(
      submitCompanyProjectReviewPath(project.id, review.id),
      {
        verdict,
        note: note.trim(),
        notes: notes.map(({ label, text, anchor }) => ({ label, text: text.trim(), anchor })),
      },
      {
        preserveScroll: true,
        preserveState: true,
        // A refusal (the review closed meanwhile, the size cap) is a redirect with an alert, which
        // the layout shows: the notes stay so the member does not lose them.
        onSuccess: (page) => {
          const flash = (page.props as { flash?: { alert?: unknown } }).flash;
          if (typeof flash?.alert === 'string') return;
          setNotes([]);
          setNote('');
          setVerdict('none');
        },
        onFinish: () => setSubmitting(false),
      },
    );
  };

  const closedVerdict = review.verdict ? REVIEW_VERDICTS[review.verdict] : null;
  const meta = [
    review.mode === 'gated' ? 'Opened by an automatic step' : 'Opened by an interactive session',
    review.requestedByName && `for ${review.requestedByName}`,
    formatDateMedium(review.createdAt),
  ].filter(Boolean);

  let explanation = 'The session that asked gets your feedback; its person closes the review.';
  if (review.gated) {
    explanation = canClose
      ? `A member's verdict closes this review and runs the workflow of task #${review.boardTaskNumber} again. Notes alone do not.`
      : `This review held task #${review.boardTaskNumber}.`;
  } else if (review.mode === 'gated') {
    explanation = 'This review collects feedback and holds no task.';
  }

  const count = notes.length;

  return (
    <>
      <Head title={`Review of ${review.pageTitle} — ${project.name}`} />
      <div className={classes.root}>
        <header className={classes.header}>
          <Group gap="sm" wrap="nowrap" style={{ minWidth: 0 }}>
            <Button
              component={Link}
              href={companyProjectReviewsPath(project.id)}
              variant="subtle"
              size="xs"
              leftSection={<IconChevronLeft size={14} />}
            >
              Reviews
            </Button>
            <Stack gap={2} style={{ minWidth: 0 }}>
              <Group gap="xs" wrap="wrap">
                <Text component="h1" fw={600} size="md" m={0}>
                  Review of {review.pageTitle}
                </Text>
                <Text size="xs" c="dimmed">
                  version {review.pageVersion}
                </Text>
                {isOpen ? (
                  <StatusBadge state="open" tone="info">
                    Open
                  </StatusBadge>
                ) : (
                  <StatusBadge state="completed" />
                )}
                {isOpen && review.gated && review.boardTaskNumber !== null && (
                  <Badge variant="outline" color="orange" tt="none">
                    Holds task #{review.boardTaskNumber}
                  </Badge>
                )}
                {!isOpen && closedVerdict && <StatusBadge tone={closedVerdict.tone}>{closedVerdict.label}</StatusBadge>}
              </Group>
              <Group gap={6} wrap="wrap">
                <Text size="xs" c="dimmed">
                  {meta.join(' · ')}
                </Text>
                {review.workflowRunId !== null && (
                  <Anchor
                    component={Link}
                    href={companyProjectWorkflowRunPath(project.id, review.workflowRunId)}
                    size="xs"
                  >
                    Run #{review.workflowRunId}
                  </Anchor>
                )}
                {review.stepName && (
                  <Text size="xs" c="dimmed">
                    Step: {review.stepName}
                  </Text>
                )}
                {review.boardTaskNumber !== null && (
                  <Anchor
                    component={Link}
                    href={companyProjectBoardPath(project.id, { n: review.boardTaskNumber })}
                    size="xs"
                  >
                    Task #{review.boardTaskNumber}
                    {review.boardTaskTitle ? ` ${review.boardTaskTitle}` : ''}
                  </Anchor>
                )}
                {!isOpen && review.closedByName && (
                  <Text size="xs" c="dimmed">
                    Closed by {review.closedByName}
                  </Text>
                )}
              </Group>
            </Stack>
          </Group>
          <Group gap="xs" wrap="nowrap">
            <Button component={Link} href={companyProjectPagePath(project.id, pageId)} variant="default" size="xs">
              Open page
            </Button>
            {!isOpen && canExecute && (
              <Button
                variant="default"
                size="xs"
                leftSection={<IconRotateClockwise size={14} />}
                onClick={() => router.post(reopenCompanyProjectReviewPath(project.id, review.id))}
              >
                Open again
              </Button>
            )}
          </Group>
        </header>

        <div className={classes.body}>
          <div className={classes.main}>
            {frameUrl ? (
              <iframe
                ref={iframeRef}
                src={frameUrl}
                title={`${review.pageTitle} — page under review`}
                sandbox="allow-scripts allow-same-origin"
                className={classes.frame}
                onLoad={() => accepting && postToCanvas({ type: 'flow:comment-mode', on: true })}
              />
            ) : (
              <div className={classes.empty}>
                <EmptyState
                  icon={<IconBrowser size={22} />}
                  title="Nothing to show"
                  description="The page has no version to review, or it is no longer served."
                />
              </div>
            )}

            {accepting && (
              <footer className={classes.footer} aria-label="Your review">
                <div className={classes.footerGrid}>
                  <Stack gap="xs">
                    <Text size="sm" fw={600}>
                      Your notes
                    </Text>
                    <PendingNotes
                      notes={notes}
                      onChange={changeNote}
                      onRemove={removeNote}
                      onHighlight={(anchor) => postToCanvas({ type: 'flow:highlight', anchor })}
                    />
                    {count >= MAX_NOTES && (
                      <Text size="xs" c="dimmed">
                        A review holds at most {MAX_NOTES} notes; the page&apos;s further notes are ignored.
                      </Text>
                    )}
                  </Stack>
                  <Stack gap="sm">
                    <Radio.Group label="Verdict" value={verdict} onChange={(value) => setVerdict(value as Verdict)}>
                      <Group gap="md" mt={4}>
                        <Radio value="looks_good" label="Looks good" />
                        <Radio value="needs_changes" label="Needs changes" />
                        <Radio value="none" label="No verdict" />
                      </Group>
                    </Radio.Group>
                    <Textarea
                      label="Note"
                      placeholder="Anything that is not about one place on the page"
                      autosize
                      minRows={2}
                      maxRows={6}
                      value={note}
                      onChange={(event) => setNote(event.currentTarget.value)}
                    />
                  </Stack>
                  <Stack gap="xs">
                    <Text size="xs" c="dimmed">
                      {count > 0 ? summary(notes) : 'No notes yet'}
                    </Text>
                    <Button onClick={submit} loading={submitting} disabled={!hasContent || incomplete}>
                      {count > 0 ? `Submit review (${plural(count, 'note')})` : 'Submit review'}
                    </Button>
                    <Text size="xs" c="dimmed">
                      Submitting as {currentUser?.name}. {explanation}
                    </Text>
                  </Stack>
                </div>
              </footer>
            )}
          </div>

          <aside className={classes.aside} aria-label="Feedback">
            <Stack gap="lg">
              <Stack gap="xs">
                <Title order={2} size="h5">
                  Feedback ({submissions.length})
                </Title>
                {review.note && (
                  <Text size="sm" c="dimmed" style={{ whiteSpace: 'pre-wrap' }}>
                    {review.note}
                  </Text>
                )}
                <ReviewSubmissionList submissions={submissions} />
              </Stack>
              {earlier.length > 0 && (
                <Stack gap="xs">
                  <Title order={2} size="h5">
                    Earlier reviews of this page
                  </Title>
                  <Stack gap={6} component="ul" m={0} p={0} style={{ listStyle: 'none' }}>
                    {earlier.map((previous) => {
                      const previousVerdict = previous.verdict ? REVIEW_VERDICTS[previous.verdict] : null;
                      return (
                        <Group key={previous.id} component="li" gap="xs" justify="space-between" wrap="nowrap">
                          <Anchor component={Link} href={companyProjectReviewPath(project.id, previous.id)} size="sm">
                            Version {previous.pageVersion}, {formatDateMedium(previous.createdAt)}
                          </Anchor>
                          <Text size="xs" c="dimmed">
                            {previous.state === 'open' ? 'Open' : (previousVerdict?.label ?? 'Completed')} ·{' '}
                            {plural(previous.submissionsCount, 'response')}
                          </Text>
                        </Group>
                      );
                    })}
                  </Stack>
                </Stack>
              )}
            </Stack>
          </aside>
        </div>
      </div>
    </>
  );
};

setPageLayout(ReviewScreen, persistentProjectLayoutNoPadding);

export default ReviewScreen;
