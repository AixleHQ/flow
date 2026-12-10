import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Badge, Button, Group, Radio, Stack, Text, Textarea, Title } from '@mantine/core';
import { IconBrowser, IconChevronLeft, IconRotateClockwise } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type { PageReview, PageReviewSubmission, Project } from '@/types/generated';

import { frameableCanvasUrl } from 'shared/lib/canvasFrame';
import { formatDateMedium } from 'shared/lib/formatDate';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { MAX_NOTES, needsText, noteFromCanvas } from 'shared/resources/reviews/canvasMessages';
import { type PendingNote, reviewDraftKey, useNoteDraft } from 'shared/resources/reviews/noteDraft';
import { PendingNotes } from 'shared/resources/reviews/PendingNotes';
import { NOTE_LABEL_ORDER, NOTE_LABELS, plural, REVIEW_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { ReviewSubmissionList } from 'shared/resources/reviews/ReviewSubmissionList';
import {
  acceptCompanyProjectReviewPath,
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

import classes from './ReviewScreen.module.css';

interface Props extends SharedProps {
  project: Project;
  review: PageReview;
  submissions: PageReviewSubmission[];
  earlier: PageReview[];
  canvasUrl: string | null;
  canvasVersion: number | null;
  canvasOrigin: string;
  pageId: number;
  canClose: boolean;
  cableStream: string;
}

type Verdict = 'looks_good' | 'needs_changes' | 'none';

const LIVE_PROPS = ['review', 'submissions', 'earlier', 'can_close'];

function summary(notes: PendingNote[]) {
  return NOTE_LABEL_ORDER.map((label) => {
    const count = notes.filter((note) => note.label === label).length;
    return count ? `${NOTE_LABELS[label].group} ${count}` : null;
  })
    .filter(Boolean)
    .join(' · ');
}

// What a member's verdict does to the task the review holds: its gate may name a column for each
// verdict; a verdict without one runs the task's column again.
function verdictExplanation(review: PageReview): string {
  const task = `task #${review.boardTaskNumber}`;
  if (!review.onPass && !review.onFail) {
    return `A member's verdict closes this review and runs the workflow of ${task} again. Notes alone do not.`;
  }
  const outcome = (column: string | null) => (column ? `moves ${task} to ${column}` : 'runs its column again');
  return `A member's verdict closes this review: Looks good ${outcome(review.onPass)}, Needs changes ${outcome(review.onFail)}. Notes alone do not.`;
}

const ReviewScreen = () => {
  const {
    project,
    currentUser,
    review,
    submissions,
    earlier,
    canvasUrl,
    canvasVersion,
    canvasOrigin,
    pageId,
    canClose,
    cableStream,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const iframeRef = useRef<HTMLIFrameElement>(null);
  const isOpen = review.state === 'open';
  const accepting = isOpen && canExecute;
  const { notes, note, setNote, addNote, changeNote, removeNote, clear } = useNoteDraft(
    reviewDraftKey(currentUser?.id, review.id),
    { active: accepting, discard: !isOpen },
  );
  const [verdict, setVerdict] = useState<Verdict>('none');
  const [submitting, setSubmitting] = useState(false);
  const frameUrl = frameableCanvasUrl(canvasUrl, canvasOrigin);

  useInertiaCableStream(cableStream, { only: LIVE_PROPS });

  useEffect(() => {
    if (!accepting) return;
    const onMessage = (event: MessageEvent) => {
      const frame = iframeRef.current?.contentWindow;
      if (!frame || event.source !== frame || event.origin !== canvasOrigin) return;
      const proposed = noteFromCanvas(event.data);
      if (proposed) addNote(proposed);
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [accepting, canvasOrigin, addNote]);

  const postToCanvas = (message: object) => iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin);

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
        page_version: canvasVersion,
      },
      {
        preserveScroll: true,
        preserveState: true,
        // A refusal (the review closed meanwhile, the size cap) is a redirect with an alert, which
        // the layout shows: the notes stay so the member does not lose them.
        onSuccess: (page) => {
          const flash = (page.props as { flash?: { alert?: unknown } }).flash;
          if (typeof flash?.alert === 'string') return;
          clear();
          setVerdict('none');
        },
        onFinish: () => setSubmitting(false),
      },
    );
  };

  const acceptVerdict = (submission: PageReviewSubmission) =>
    router.post(
      acceptCompanyProjectReviewPath(project.id, review.id),
      { submission_id: submission.id },
      { preserveScroll: true, preserveState: true },
    );

  const closedVerdict = review.verdict ? REVIEW_VERDICTS[review.verdict] : null;
  const meta = [
    review.mode === 'gated' ? 'Opened by an automatic step' : 'Opened by an interactive session',
    review.requestedByName && `asked by ${review.requestedByName}`,
    isOpen && (review.mode === 'gated' ? 'any member decides' : 'any reviewer decides'),
    formatDateMedium(review.createdAt),
  ].filter(Boolean);

  let explanation =
    "The session that asked gets your feedback. The first verdict closes the review, yours or anyone's on the page; notes alone do not.";
  if (review.gated) {
    explanation = canClose ? verdictExplanation(review) : `This review held task #${review.boardTaskNumber}.`;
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
                  {canvasVersion !== null && canvasVersion !== review.pageVersion
                    ? `opened on version ${review.pageVersion} · showing version ${canvasVersion}`
                    : `version ${review.pageVersion}`}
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
                {!isOpen && review.closedReason === 'session_ended' && (
                  <Text size="xs" c="dimmed">
                    Closed when the session that asked ended
                  </Text>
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
                    {notes.length === 0 && (
                      <Text size="sm" c="dimmed">
                        Click anything on the page to comment on it. Your notes wait here until you submit.
                      </Text>
                    )}
                    <PendingNotes
                      notes={notes}
                      noun="note"
                      label="Your notes"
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
                <ReviewSubmissionList
                  submissions={submissions}
                  onAccept={canClose && accepting ? acceptVerdict : undefined}
                />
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
