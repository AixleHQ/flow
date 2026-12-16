import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Anchor,
  Badge,
  Button,
  Popover,
  SegmentedControl,
  Spoiler,
  Stack,
  Tabs,
  Text,
  Textarea,
} from '@mantine/core';
import {
  IconArrowUpRight,
  IconBrowser,
  IconChevronLeft,
  IconInfoCircle,
  IconRotateClockwise,
} from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type { PageReview, PageReviewSubmission, Project } from '@/types/generated';

import { frameableCanvasUrl } from 'shared/lib/canvasFrame';
import { formatDateMedium } from 'shared/lib/formatDate';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { MAX_NOTES, needsText, noteFromCanvas } from 'shared/resources/reviews/canvasMessages';
import { CanvasViewControls } from 'shared/resources/reviews/CanvasViewControls';
import { type PendingNote, reviewDraftKey, useNoteDraft } from 'shared/resources/reviews/noteDraft';
import { PendingNotes } from 'shared/resources/reviews/PendingNotes';
import { ReviewNote } from 'shared/resources/reviews/ReviewNote';
import { NOTE_LABEL_ORDER, NOTE_LABELS, plural, REVIEW_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { ReviewSubmissionList } from 'shared/resources/reviews/ReviewSubmissionList';
import { type CanvasDocument, PAGE_VIEW, useCanvasDocuments } from 'shared/resources/reviews/useCanvasDocuments';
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
  documents: CanvasDocument[];
  pageId: number;
  canClose: boolean;
  cableStream: string;
}

type Verdict = 'looks_good' | 'needs_changes';

const VERDICTS: { value: Verdict; label: string }[] = [
  { value: 'looks_good', label: 'Looks good' },
  { value: 'needs_changes', label: 'Needs changes' },
];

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

// What the chosen verdict does to the task a gated review holds.
function verdictOutcome(review: PageReview, verdict: Verdict): string {
  const task = `task #${review.boardTaskNumber}`;
  if (!review.onPass && !review.onFail) return `Closes this review and runs the workflow of ${task} again.`;
  const column = verdict === 'looks_good' ? review.onPass : review.onFail;
  return column
    ? `Closes this review and moves ${task} to ${column}.`
    : `Closes this review and runs ${task}'s column again.`;
}

// Pending notes per view of the canvas: the page's own, and each document's.
function noteCounts(notes: PendingNote[]): Record<string, number> {
  const counts: Record<string, number> = {};
  for (const n of notes) {
    const view = n.anchor?.file ?? PAGE_VIEW;
    counts[view] = (counts[view] ?? 0) + 1;
  }
  return counts;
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
    documents,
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
  const [verdict, setVerdict] = useState<Verdict | null>(null);
  // Reviewing is commenting, so the mode starts on; off, the page works as its readers use it.
  const [commenting, setCommenting] = useState(true);
  const commentMode = accepting && commenting;
  const [submitting, setSubmitting] = useState(false);
  const [tab, setTab] = useState<string | null>(!accepting && submissions.length > 0 ? 'feedback' : 'review');
  const frameUrl = frameableCanvasUrl(canvasUrl, canvasOrigin);
  const canvasView = useCanvasDocuments({ frameRef: iframeRef, canvasOrigin, pageUrl: frameUrl, documents });
  const { placeNote } = canvasView;

  useInertiaCableStream(cableStream, { only: LIVE_PROPS });

  useEffect(() => {
    if (!accepting) return;
    const onMessage = (event: MessageEvent) => {
      const frame = iframeRef.current?.contentWindow;
      if (!frame || event.source !== frame || event.origin !== canvasOrigin) return;
      const proposed = noteFromCanvas(event.data);
      if (proposed) addNote(placeNote(proposed));
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [accepting, canvasOrigin, addNote, placeNote]);

  const postToCanvas = (message: object) => iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin);
  useEffect(() => {
    iframeRef.current?.contentWindow?.postMessage({ type: 'flow:comment-mode', on: commentMode }, canvasOrigin);
  }, [commentMode, canvasOrigin]);

  const incomplete = notes.some((n) => needsText(n.label) && !n.text.trim());
  const hasContent = verdict !== null || note.trim() !== '' || notes.length > 0;

  const submit = () => {
    if (!accepting || !hasContent || incomplete) return;
    setSubmitting(true);
    router.post(
      submitCompanyProjectReviewPath(project.id, review.id),
      {
        verdict: verdict ?? 'none',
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
          setVerdict(null);
          setTab('feedback');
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
  const verdictLine = verdict && review.gated && canClose ? verdictOutcome(review, verdict) : explanation;

  const count = notes.length;
  const notesByView = noteCounts(notes);

  return (
    <>
      <Head title={`Review of ${review.pageTitle} — ${project.name}`} />
      <div className={classes.root}>
        <header className={classes.header}>
          <Button
            component={Link}
            href={companyProjectReviewsPath(project.id)}
            variant="subtle"
            size="xs"
            leftSection={<IconChevronLeft size={14} />}
          >
            Reviews
          </Button>
          <Text component="h1" fw={600} size="md" m={0} truncate className={classes.title}>
            Review of {review.pageTitle}
          </Text>
          <Text size="xs" c="dimmed" className={classes.nowrap}>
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
          {!isOpen && closedVerdict && <StatusBadge tone={closedVerdict.tone}>{closedVerdict.label}</StatusBadge>}
          {review.boardTaskNumber !== null && (
            <Badge
              component={Link}
              href={companyProjectBoardPath(project.id, { n: review.boardTaskNumber })}
              variant="outline"
              color={isOpen && review.gated ? 'orange' : 'gray'}
              tt="none"
              className={classes.taskChip}
              title={review.boardTaskTitle ?? undefined}
            >
              {isOpen && review.gated ? `Holds task #${review.boardTaskNumber}` : `Task #${review.boardTaskNumber}`}
            </Badge>
          )}
          <div className={classes.spacer} />
          <Popover position="bottom-end" width={320} shadow="md" withArrow>
            <Popover.Target>
              <ActionIcon variant="subtle" color="gray" size="md" aria-label="Review details">
                <IconInfoCircle size={16} />
              </ActionIcon>
            </Popover.Target>
            <Popover.Dropdown>
              <Stack gap={6}>
                <Text size="sm">{meta.join(' · ')}</Text>
                {review.workflowRunId !== null && (
                  <Anchor
                    component={Link}
                    href={companyProjectWorkflowRunPath(project.id, review.workflowRunId)}
                    size="sm"
                  >
                    Run #{review.workflowRunId}
                    {review.stepName ? ` · step ${review.stepName}` : ''}
                  </Anchor>
                )}
                {review.boardTaskNumber !== null && (
                  <Anchor
                    component={Link}
                    href={companyProjectBoardPath(project.id, { n: review.boardTaskNumber })}
                    size="sm"
                  >
                    Task #{review.boardTaskNumber}
                    {review.boardTaskTitle ? ` ${review.boardTaskTitle}` : ''}
                  </Anchor>
                )}
                {!isOpen && review.closedReason === 'session_ended' && (
                  <Text size="sm" c="dimmed">
                    Closed when the session that asked ended
                  </Text>
                )}
                {!isOpen && review.closedByName && (
                  <Text size="sm" c="dimmed">
                    Closed by {review.closedByName}
                  </Text>
                )}
              </Stack>
            </Popover.Dropdown>
          </Popover>
          <Button
            component={Link}
            href={companyProjectPagePath(project.id, pageId)}
            variant="default"
            size="xs"
            rightSection={<IconArrowUpRight size={14} />}
          >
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
        </header>

        <div className={classes.body}>
          <div className={classes.main}>
            {frameUrl && (accepting || documents.length > 0 || canvasView.annotations) && (
              <div className={classes.viewBar}>
                <CanvasViewControls
                  documents={documents}
                  current={canvasView.current}
                  onShow={canvasView.show}
                  annotations={canvasView.annotations}
                  clean={canvasView.clean}
                  onClean={canvasView.showClean}
                  noteCounts={accepting ? notesByView : undefined}
                />
                <div className={classes.spacer} />
                {accepting && (
                  <SegmentedControl
                    size="xs"
                    aria-label="Clicks on the page"
                    value={commenting ? 'comment' : 'use'}
                    onChange={(value) => setCommenting(value === 'comment')}
                    data={[
                      { value: 'comment', label: 'Comment' },
                      { value: 'use', label: 'Use page' },
                    ]}
                    title={
                      commentMode
                        ? 'Click anything to comment on it. Use page to follow its links.'
                        : 'Clicks work as on the page. Comment to leave notes.'
                    }
                  />
                )}
              </div>
            )}
            {frameUrl && canvasView.src ? (
              <iframe
                ref={iframeRef}
                src={canvasView.src}
                title={
                  canvasView.shownDocument
                    ? `${canvasView.shownDocument.name} — document under review`
                    : `${review.pageTitle} — page under review`
                }
                sandbox="allow-scripts allow-same-origin"
                className={classes.frame}
                onLoad={() => {
                  if (commentMode) postToCanvas({ type: 'flow:comment-mode', on: true });
                  canvasView.onLoad();
                }}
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
          </div>

          <aside className={classes.aside} aria-label="Review">
            <Tabs value={tab} onChange={setTab} className={classes.tabs}>
              <Tabs.List className={classes.tabList}>
                <Tabs.Tab value="review">Review</Tabs.Tab>
                <Tabs.Tab
                  value="feedback"
                  rightSection={
                    submissions.length > 0 ? (
                      <Badge size="xs" variant="light" color="gray" circle>
                        {submissions.length}
                      </Badge>
                    ) : undefined
                  }
                >
                  Submitted
                </Tabs.Tab>
                {earlier.length > 0 && <Tabs.Tab value="history">History</Tabs.Tab>}
              </Tabs.List>

              <Tabs.Panel value="review" className={classes.panel}>
                <Stack gap="lg">
                  {review.note && (
                    <section aria-label="From the agent">
                      <Text className={classes.sectionLabel}>From the agent</Text>
                      <Spoiler maxHeight={accepting ? 180 : 10000} showLabel="Show all" hideLabel="Show less">
                        <ReviewNote source={review.note} />
                      </Spoiler>
                    </section>
                  )}
                  {accepting && (
                    <section aria-label="Your notes">
                      <Text className={classes.sectionLabel}>{count > 0 ? `Your notes · ${count}` : 'Your notes'}</Text>
                      {count === 0 && (
                        <Text size="sm" c="dimmed">
                          Click anything on the page, or on one of its documents, to leave a note there. Your notes wait
                          here until you submit; then they are under Submitted, with everyone else&apos;s.
                        </Text>
                      )}
                      <PendingNotes
                        notes={notes}
                        noun="note"
                        label="Your notes"
                        onChange={changeNote}
                        onRemove={removeNote}
                        onHighlight={canvasView.highlight}
                      />
                      {count >= MAX_NOTES && (
                        <Text size="xs" c="dimmed" mt="xs">
                          A review holds at most {MAX_NOTES} notes; the page&apos;s further notes are ignored.
                        </Text>
                      )}
                    </section>
                  )}
                  {!review.note && !accepting && (
                    <Text size="sm" c="dimmed">
                      The agent left no note with this review.
                    </Text>
                  )}
                </Stack>
              </Tabs.Panel>

              <Tabs.Panel value="feedback" className={classes.panel}>
                <ReviewSubmissionList
                  submissions={submissions}
                  onAccept={canClose && accepting ? acceptVerdict : undefined}
                  onHighlight={canvasView.highlight}
                  emptyText="Nothing submitted yet. Notes from members here and from visitors on the page's own address arrive here once they submit."
                />
              </Tabs.Panel>

              {earlier.length > 0 && (
                <Tabs.Panel value="history" className={classes.panel}>
                  <Stack gap={8} component="ul" m={0} p={0} style={{ listStyle: 'none' }} aria-label="Earlier reviews">
                    {earlier.map((previous) => {
                      const previousVerdict = previous.verdict ? REVIEW_VERDICTS[previous.verdict] : null;
                      return (
                        <Stack key={previous.id} component="li" gap={2}>
                          <Anchor component={Link} href={companyProjectReviewPath(project.id, previous.id)} size="sm">
                            Version {previous.pageVersion}, {formatDateMedium(previous.createdAt)}
                          </Anchor>
                          <Text size="xs" c="dimmed">
                            {previous.state === 'open' ? 'Open' : (previousVerdict?.label ?? 'Completed')} ·{' '}
                            {plural(previous.submissionsCount, 'response')}
                          </Text>
                        </Stack>
                      );
                    })}
                  </Stack>
                </Tabs.Panel>
              )}
            </Tabs>

            {accepting && (
              <section className={classes.form} aria-label="Your review">
                <Button.Group aria-label="Verdict">
                  {VERDICTS.map((option) => (
                    <Button
                      key={option.value}
                      fullWidth
                      size="sm"
                      variant={verdict === option.value ? 'filled' : 'default'}
                      color={option.value === 'looks_good' ? 'teal' : 'orange'}
                      aria-pressed={verdict === option.value}
                      onClick={() => setVerdict((current) => (current === option.value ? null : option.value))}
                    >
                      {option.label}
                    </Button>
                  ))}
                </Button.Group>
                <Text size="xs" c="dimmed">
                  {verdictLine}
                </Text>
                <Textarea
                  label="Overall note"
                  placeholder="Anything that is not about one place"
                  size="sm"
                  autosize
                  minRows={1}
                  maxRows={4}
                  value={note}
                  onChange={(event) => setNote(event.currentTarget.value)}
                />
                <Button onClick={submit} loading={submitting} disabled={!hasContent || incomplete} fullWidth>
                  {count > 0 ? `Submit review (${plural(count, 'note')})` : 'Submit review'}
                </Button>
                {count > 0 && (
                  <Text size="xs" c="dimmed" ta="center">
                    {summary(notes)}
                  </Text>
                )}
              </section>
            )}
          </aside>
        </div>
      </div>
    </>
  );
};

setPageLayout(ReviewScreen, persistentProjectLayoutNoPadding);

export default ReviewScreen;
