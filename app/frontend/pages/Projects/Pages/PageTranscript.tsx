import { Badge, Button, Group, Stack, Text, Textarea } from '@mantine/core';
import { type ReactNode, useEffect, useRef, useState } from 'react';

import type { PageMessage, PageReviewSubmission } from '@/types/generated';

import { formatDateTimeShort } from 'shared/lib/formatDate';
import { MarkdownPreview } from 'shared/resources/assets/MarkdownPreview';
import { anchorLabel, type CanvasNote, noteFromServer } from 'shared/resources/reviews/canvasMessages';
import { REVIEW_VERDICTS, SUBMISSION_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { type Highlight, NoteLine, NoteText, PlaceButton, TextButton } from './PageNote';
import { ReviewDetails } from './PageReviewBanner';
import classes from './PageScreen.module.css';
import type { MessageThread, ShownReview, StreamItem } from './pageStream';
import { closedLine, type Verdict, verdictOutcome } from './reviewOutcome';

export interface ReplyTarget {
  n: number;
  place: string | null;
}

const authorOf = (message: PageMessage) =>
  message.role === 'agent' ? 'Page agent' : (message.authorName ?? 'Visitor');

function MessageHead({ message }: { message: PageMessage }) {
  return (
    <Group gap={6} wrap="wrap">
      <Text size="xs" fw={600}>
        {authorOf(message)}
      </Text>
      {message.role === 'visitor' && !message.verified && (
        <Badge size="xs" variant="outline" color="gray" tt="none">
          unverified
        </Badge>
      )}
      {message.via === 'canvas' && (
        <Badge size="xs" variant="light" color="gray" tt="none">
          via canvas
        </Badge>
      )}
      <Text size="xs" c="dimmed">
        {formatDateTimeShort(message.createdAt)}
      </Text>
    </Group>
  );
}

function MessageItem({ message, onShowVersion }: { message: PageMessage; onShowVersion: (n: number) => void }) {
  const isAgent = message.role === 'agent';
  const drew = isAgent ? message.canvasVersion : null;
  return (
    <article className={classes.message} data-role={message.role} aria-label={`Message from ${authorOf(message)}`}>
      <MessageHead message={message} />
      {isAgent ? <MarkdownPreview source={message.body} /> : <NoteText>{message.body}</NoteText>}
      {drew !== null && <TextButton onClick={() => onShowVersion(drew)}>Show version {drew}</TextButton>}
    </article>
  );
}

function ChangeForm({
  action,
  onAdd,
  onCancel,
}: {
  action: string;
  onAdd: (text: string) => void;
  onCancel: () => void;
}) {
  const [text, setText] = useState('');
  return (
    <Stack gap={6}>
      <Textarea
        aria-label="What should change?"
        placeholder="What should change?"
        size="sm"
        autosize
        minRows={2}
        maxRows={6}
        data-autofocus
        value={text}
        onChange={(event) => setText(event.currentTarget.value)}
      />
      <Group gap="md">
        <Button size="xs" disabled={!text.trim()} onClick={() => onAdd(text.trim())}>
          {action}
        </Button>
        <TextButton onClick={onCancel}>Cancel</TextButton>
      </Group>
    </Stack>
  );
}

function ThreadItem({
  thread,
  waitingLine,
  canReply,
  reviewing,
  onReply,
  onAddNote,
  onHighlight,
  onShowVersion,
}: {
  thread: MessageThread;
  waitingLine: string | null;
  canReply: boolean;
  reviewing: boolean;
  onReply: (target: ReplyTarget) => void;
  onAddNote: (note: CanvasNote) => void;
  onHighlight: Highlight;
  onShowVersion: (n: number) => void;
}) {
  const [changing, setChanging] = useState(false);
  const { message, notes } = thread;
  const question = notes.find((n) => n.label === 'question');
  const only = notes.length === 1 && question ? question : null;
  const anchor = (question ?? notes[0]).anchor;

  return (
    <article className={classes.entry} aria-label={`Message from ${authorOf(message)}`}>
      <MessageHead message={message} />
      {message.text.trim() && <NoteText>{message.text}</NoteText>}
      {only ? (
        <>
          {only.anchor && <PlaceButton anchor={only.anchor} onHighlight={onHighlight} />}
          <NoteText>{only.text}</NoteText>
        </>
      ) : (
        notes.map((note, index) => <NoteLine key={index} note={note} onHighlight={onHighlight} />)
      )}
      {thread.replies.map((reply) => (
        <MessageItem key={reply.id} message={reply} onShowVersion={onShowVersion} />
      ))}
      {!thread.answered && waitingLine && (
        <Text size="xs" c="var(--app-info-fg)">
          {waitingLine}
        </Text>
      )}
      {changing && question && (
        <ChangeForm
          action={reviewing ? 'Add to review' : 'Add comment'}
          onAdd={(text) => {
            onAddNote({ label: 'change', text, anchor: question.anchor });
            setChanging(false);
          }}
          onCancel={() => setChanging(false)}
        />
      )}
      {!changing && thread.answered && (canReply || (reviewing && question)) && (
        <Group gap="md">
          {canReply && (
            <TextButton onClick={() => onReply({ n: message.n, place: anchor && anchorLabel(anchor) })}>
              Reply
            </TextButton>
          )}
          {question && <TextButton onClick={() => setChanging(true)}>Make it a change</TextButton>}
        </Group>
      )}
    </article>
  );
}

const DELIVERY: Record<'waiting' | 'undeliverable', string> = {
  waiting: 'Waiting to reach the session',
  undeliverable: 'Not delivered: the session that asked has ended',
};

function deliveryLine({ delivery, deliveredAt }: PageReviewSubmission) {
  if (!delivery) return null;
  if (delivery !== 'delivered') return DELIVERY[delivery];
  return deliveredAt ? `Reached the session ${formatDateTimeShort(deliveredAt)}` : 'Reached the session';
}

function SubmissionItem({
  review,
  submission,
  onAccept,
  onHighlight,
}: {
  review: ShownReview;
  submission: PageReviewSubmission;
  onAccept?: () => void;
  onHighlight: Highlight;
}) {
  const verdict = submission.verdict === 'none' ? null : SUBMISSION_VERDICTS[submission.verdict];
  const delivery = deliveryLine(submission);
  const version = submission.pageVersion ?? review.pageVersion;
  return (
    <article className={classes.entry} data-review={review.id} aria-label={`Review from ${submission.reviewerName}`}>
      <Group justify="space-between" gap="xs" wrap="nowrap">
        <Text size="sm" fw={600} className={classes.noteText}>
          {submission.reviewerName}
          {!submission.verified && ' (visitor)'}
        </Text>
        {verdict && <StatusBadge tone={verdict.tone}>{verdict.label}</StatusBadge>}
      </Group>
      <Text size="xs" c="dimmed">
        {submission.verified ? `Review of version ${version}` : `Name not verified · version ${version}`}
        {submission.via === 'mcp' && ' · via MCP'} · {formatDateTimeShort(submission.createdAt)}
      </Text>
      {submission.note && <NoteText>{submission.note}</NoteText>}
      {submission.notes.map((note, index) => (
        <NoteLine key={index} note={noteFromServer(note)} onHighlight={onHighlight} />
      ))}
      {delivery && (
        <Text size="xs" c={submission.delivery === 'undeliverable' ? 'var(--app-warning-fg)' : 'dimmed'}>
          {delivery}
        </Text>
      )}
      {onAccept && (
        <>
          <Button variant="default" size="xs" onClick={onAccept} style={{ alignSelf: 'flex-start' }}>
            Accept this verdict
          </Button>
          <Text size="xs" c="dimmed">
            {verdictOutcome(review, submission.verdict as Verdict)}
          </Text>
        </>
      )}
    </article>
  );
}

function ClosureItem({ projectId, review, canReopen }: { projectId: number; review: ShownReview; canReopen: boolean }) {
  const verdict = review.verdict ? REVIEW_VERDICTS[review.verdict]?.label : null;
  return (
    <Group className={classes.closure} data-review={review.id} gap={4} wrap="nowrap" justify="center">
      <Text size="xs" c="dimmed">
        {closedLine(review)}
        {` · version ${review.pageVersion}`}
        {verdict && ` · ${verdict}`}
      </Text>
      <ReviewDetails projectId={projectId} review={review} canReopen={canReopen} />
    </Group>
  );
}

export function PageTranscript({
  projectId,
  stream,
  focusReview,
  waitingLine,
  chatOpen,
  openReviewId,
  canExecute,
  intro,
  onReply,
  onAccept,
  onAddNote,
  onHighlight,
  onShowVersion,
}: {
  projectId: number;
  stream: StreamItem[];
  /** The review a link names: the discussion opens on it. */
  focusReview: number | null;
  waitingLine: string | null;
  chatOpen: boolean;
  openReviewId: number | null;
  canExecute: boolean;
  intro: ReactNode;
  onReply: (target: ReplyTarget) => void;
  onAccept: (review: ShownReview, submission: PageReviewSubmission) => void;
  onAddNote: (note: CanvasNote) => void;
  onHighlight: Highlight;
  onShowVersion: (n: number) => void;
}) {
  const boxRef = useRef<HTMLDivElement>(null);
  const placed = useRef(false);
  const atBottom = useRef(true);

  useEffect(() => {
    const box = boxRef.current;
    if (!box) return;
    const named = !placed.current && focusReview !== null && box.querySelector(`[data-review="${focusReview}"]`);
    placed.current = true;
    if (named) named.scrollIntoView({ block: 'nearest' });
    else if (atBottom.current) box.scrollTop = box.scrollHeight;
  }, [stream, focusReview]);

  return (
    <div
      ref={boxRef}
      className={classes.transcript}
      role="log"
      aria-label="Discussion"
      onScroll={(event) => {
        const box = event.currentTarget;
        atBottom.current = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
      }}
    >
      {stream.length === 0 && intro}
      {stream.map((item) => {
        switch (item.kind) {
          case 'message':
            return <MessageItem key={item.key} message={item.message} onShowVersion={onShowVersion} />;
          case 'thread':
            return (
              <ThreadItem
                key={item.key}
                thread={item}
                waitingLine={waitingLine}
                canReply={canExecute && chatOpen}
                reviewing={canExecute && openReviewId !== null}
                onReply={onReply}
                onAddNote={onAddNote}
                onHighlight={onHighlight}
                onShowVersion={onShowVersion}
              />
            );
          case 'submission': {
            const { review, submission } = item;
            // An interactive session's review closes on a visitor's verdict by itself.
            const acceptable =
              canExecute &&
              review.state === 'open' &&
              review.mode === 'gated' &&
              !submission.verified &&
              submission.verdict !== 'none';
            return (
              <SubmissionItem
                key={item.key}
                review={review}
                submission={submission}
                onAccept={acceptable ? () => onAccept(review, submission) : undefined}
                onHighlight={onHighlight}
              />
            );
          }
          default:
            return (
              <ClosureItem
                key={item.key}
                projectId={projectId}
                review={item.review}
                canReopen={canExecute && openReviewId === null}
              />
            );
        }
      })}
    </div>
  );
}
