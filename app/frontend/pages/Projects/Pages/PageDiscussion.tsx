import { Button, Group, Stack, Text, Textarea } from '@mantine/core';
import { useMemo, useState } from 'react';

import type { Page, PageReviewSubmission } from '@/types/generated';

import { isIncomplete } from 'shared/resources/reviews/canvasMessages';
import type { NoteDraft, PendingNote } from 'shared/resources/reviews/noteDraft';
import { plural } from 'shared/resources/reviews/reviewNotes';
import { acceptCompanyProjectReviewPath, messagesCompanyProjectPagePath } from 'shared/routes';

import { OlderVersionModal } from './OlderVersionModal';
import { PageFinishReview } from './PageFinishReview';
import { type Highlight, NoteEditor, NoteLine, TextButton } from './PageNote';
import { PageReviewBanner } from './PageReviewBanner';
import classes from './PageScreen.module.css';
import { chatActivity } from './pageStatus';
import type { ShownReview, StreamItem } from './pageStream';
import { PageTranscript, type ReplyTarget } from './PageTranscript';
import { notesParam, postDraft } from './postDraft';
import type { ReviewWork } from './reviewOutcome';

function waitingLine(page: Page, reviewing: boolean): string | null {
  if (!page.live || !page.chatEnabled || page.chatStatus === 'paused') return null;
  if (page.chatStatus === 'working') {
    return `The agent is working on an answer.${reviewing ? ' You can go on reviewing.' : ''}`;
  }
  if (['starting', 'waking', 'none', 'suspended'].includes(page.chatStatus)) {
    return 'The agent is starting. It answers here.';
  }
  return "Waiting for the agent's answer.";
}

function UnsentComments({
  draft,
  sending,
  onSend,
  onHighlight,
}: {
  draft: NoteDraft;
  sending: boolean;
  onSend?: (note: PendingNote) => void;
  onHighlight: Highlight;
}) {
  const [editing, setEditing] = useState<number | null>(null);
  return (
    <section className={classes.unsent} aria-label="Comments not sent yet">
      <Text size="xs" fw={600}>
        {plural(draft.notes.length, 'comment')} not sent yet
      </Text>
      {!onSend && (
        <Text size="xs" c="dimmed">
          To send them, turn chat on in Settings or open a review again.
        </Text>
      )}
      <Stack gap="sm" component="ul" m={0} p={0} className={classes.list}>
        {draft.notes.map((note, index) => (
          <li key={note.key}>
            {editing === note.key || isIncomplete(note) ? (
              <NoteEditor
                note={note}
                index={index}
                draft={draft}
                onHighlight={onHighlight}
                onDone={() => setEditing(null)}
              />
            ) : (
              <Stack gap={4}>
                <NoteLine note={note} onHighlight={onHighlight} />
                <Group gap="md">
                  {onSend && (
                    <TextButton onClick={() => onSend(note)} disabled={sending} label={`Send comment ${index + 1} now`}>
                      Send now
                    </TextButton>
                  )}
                  <TextButton onClick={() => setEditing(note.key)} label={`Edit comment ${index + 1}`}>
                    Edit
                  </TextButton>
                  <TextButton onClick={() => draft.removeNotes([note])} label={`Remove comment ${index + 1}`}>
                    Remove
                  </TextButton>
                </Group>
              </Stack>
            )}
          </li>
        ))}
      </Stack>
    </section>
  );
}

export function PageDiscussion({
  projectId,
  page,
  stream,
  reviews,
  work,
  version,
  canExecute,
  canComment,
  draft,
  focusReview,
  onHighlight,
  onShowVersion,
}: {
  projectId: number;
  page: Page;
  stream: StreamItem[];
  /** Newest first. */
  reviews: ShownReview[];
  work: ReviewWork | null;
  /** The version in front of the member, which may be older than the page's latest. */
  version: number | null;
  canExecute: boolean;
  canComment: boolean;
  draft: NoteDraft;
  focusReview: number | null;
  onHighlight: Highlight;
  onShowVersion: (n: number) => void;
}) {
  const [finishing, setFinishing] = useState(false);
  const [sending, setSending] = useState(false);
  const [replyTo, setReplyTo] = useState<ReplyTarget | null>(null);
  const [accepting, setAccepting] = useState<{ review: ShownReview; submission: PageReviewSubmission } | null>(null);
  const [confirming, setConfirming] = useState(false);
  const review = reviews.find((r) => r.state === 'open') ?? null;
  const last = review ?? reviews[0] ?? null;
  const chatOpen = page.live && page.chatEnabled;
  const { notes, message, setMessage } = draft;

  // A review takes the notes when it is finished; without one they go with the next message.
  const comments = useMemo(() => (review ? [] : notes), [review, notes]);
  const canSend =
    chatOpen && !sending && (message.trim() !== '' || comments.length > 0) && !comments.some(isIncomplete);

  const post = (text: string, sent: PendingNote[], replyN: number | null, onSent: () => void) => {
    setSending(true);
    postDraft(
      messagesCompanyProjectPagePath(projectId, page.id),
      {
        text,
        notes: notesParam(sent),
        canvas_version: version,
        ...(replyN !== null && { reply_to: replyN }),
      },
      { onSent, onFinish: () => setSending(false) },
    );
  };

  const send = () => {
    if (!canSend) return;
    post(message.trim(), comments, replyTo?.n ?? null, () => {
      draft.removeNotes(comments);
      setMessage('');
      setReplyTo(null);
    });
  };

  const accept = (accepted: ShownReview, submission: PageReviewSubmission) => {
    if ((submission.pageVersion ?? accepted.pageVersion) < page.latestVersion) {
      setAccepting({ review: accepted, submission });
      setConfirming(true);
      return;
    }
    postDraft(acceptCompanyProjectReviewPath(projectId, accepted.id), { submission_id: submission.id });
  };

  const acceptOlder = () => {
    if (!accepting) return;
    setSending(true);
    postDraft(
      acceptCompanyProjectReviewPath(projectId, accepting.review.id),
      { submission_id: accepting.submission.id, confirm_older_version: true },
      {
        onFinish: () => {
          setSending(false);
          setConfirming(false);
        },
      },
    );
  };

  if (finishing && review) {
    return (
      <PageFinishReview
        key={review.id}
        projectId={projectId}
        review={review}
        version={version}
        latestVersion={page.latestVersion}
        draft={draft}
        onHighlight={onHighlight}
        onShowVersion={onShowVersion}
        onClose={() => setFinishing(false)}
      />
    );
  }

  const readers = page.passwordAccess ? 'Everyone with the password' : 'Everyone who can open the page in Flow';
  const intro =
    review && canComment && notes.length === 0 ? (
      <div className={classes.entry}>
        <Text size="sm" fw={600}>
          Click any place on the page to comment
        </Text>
        <Text size="sm">
          {chatOpen && 'A question goes to the agent at once. '}
          {chatOpen ? 'Everything else waits' : 'Your notes wait here'} until you finish the review.
        </Text>
      </div>
    ) : (
      <Text size="xs" c="dimmed">
        {page.chatEnabled
          ? `Questions and answers appear here. ${readers} sees them.`
          : 'Reviews of the page appear here.'}
      </Text>
    );

  let closed: string | null = null;
  if (!page.live) closed = 'This page is not live, so its chat is closed.';
  else if (!page.chatEnabled) closed = 'Chat is off on this page. Turn it on in Settings.';
  const hasConversation = page.chatEnabled || stream.some((i) => i.kind === 'message' || i.kind === 'thread');

  return (
    <>
      {last && (
        <PageReviewBanner
          projectId={projectId}
          review={last}
          work={work}
          canExecute={canExecute}
          empty={notes.length === 0}
          onFinish={() => setFinishing(true)}
        />
      )}
      <PageTranscript
        projectId={projectId}
        stream={stream}
        focusReview={focusReview}
        waitingLine={waitingLine(page, review !== null)}
        chatOpen={chatOpen}
        openReviewId={review?.id ?? null}
        canExecute={canExecute}
        intro={intro}
        onReply={setReplyTo}
        onAccept={accept}
        onAddNote={draft.addNote}
        onHighlight={onHighlight}
        onShowVersion={onShowVersion}
      />
      {canExecute && comments.length > 0 && (
        <UnsentComments
          draft={draft}
          sending={sending}
          onSend={chatOpen ? (note) => post('', [note], null, () => draft.removeNotes([note])) : undefined}
          onHighlight={onHighlight}
        />
      )}
      {canExecute && hasConversation && (
        <div className={classes.composer}>
          <Text size="xs" c="dimmed" role="status">
            {closed ?? chatActivity(page)}
          </Text>
          {replyTo && (
            <Group gap="xs" wrap="nowrap" justify="space-between">
              <Text size="xs" truncate>
                Replying{replyTo.place && ` about ${replyTo.place}`}
              </Text>
              <TextButton onClick={() => setReplyTo(null)} label="Cancel the reply">
                Cancel
              </TextButton>
            </Group>
          )}
          <Group gap="xs" wrap="nowrap" align="flex-end">
            <Textarea
              aria-label="Message"
              placeholder={chatOpen ? 'Message the agent' : 'Chat is closed'}
              size="sm"
              autosize
              minRows={1}
              maxRows={6}
              value={message}
              disabled={!chatOpen}
              style={{ flex: 1 }}
              onChange={(event) => setMessage(event.currentTarget.value)}
              onKeyDown={(event) => {
                if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
                  event.preventDefault();
                  send();
                }
              }}
            />
            <Button
              variant="default"
              size="sm"
              onClick={send}
              loading={sending}
              disabled={!canSend}
              style={{ flexShrink: 0 }}
            >
              {comments.length > 0 ? `Send (${plural(comments.length, 'comment')})` : 'Send'}
            </Button>
          </Group>
        </div>
      )}
      {canExecute && review && notes.length > 0 && (
        <div className={classes.tray}>
          <Text size="sm" fw={600}>
            Your review · {plural(notes.length, 'note')}
          </Text>
          <Button size="sm" onClick={() => setFinishing(true)}>
            Finish review
          </Button>
        </div>
      )}
      {accepting && (
        <OlderVersionModal
          opened={confirming}
          reviewer={accepting.submission.reviewerName}
          version={accepting.submission.pageVersion ?? accepting.review.pageVersion}
          latest={page.latestVersion}
          action="Accept"
          loading={sending}
          onConfirm={acceptOlder}
          onShowLatest={() => {
            setConfirming(false);
            onShowVersion(page.latestVersion);
          }}
          onClose={() => setConfirming(false)}
        />
      )}
    </>
  );
}
