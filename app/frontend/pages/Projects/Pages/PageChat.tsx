import { router } from '@inertiajs/react';
import { Badge, Button, Group, Stack, Text, Textarea, UnstyledButton } from '@mantine/core';
import { IconSend } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type { Page, PageMessage } from '@/types/generated';

import { formatTime } from 'shared/lib/formatDate';
import { MarkdownPreview } from 'shared/resources/assets/MarkdownPreview';
import { type CanvasAnchor, needsText } from 'shared/resources/reviews/canvasMessages';
import type { PendingNote, useNoteDraft } from 'shared/resources/reviews/noteDraft';
import { PendingNotes } from 'shared/resources/reviews/PendingNotes';
import { plural } from 'shared/resources/reviews/reviewNotes';
import { messagesCompanyProjectPagePath } from 'shared/routes';

import classes from './PageScreen.module.css';
import { chatActivity } from './pageStatus';

function MessageItem({ message, onShowVersion }: { message: PageMessage; onShowVersion: (n: number) => void }) {
  const isAgent = message.role === 'agent';
  const author = isAgent ? 'Page agent' : (message.authorName ?? 'Visitor');
  const drewVersion = message.canvasVersion;

  return (
    <article className={isAgent ? classes.messageAgent : classes.message} aria-label={`Message from ${author}`}>
      <Group gap={6} wrap="wrap" mb={4}>
        <Text size="xs" fw={600}>
          {author}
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
        {message.state === 'queued' && !isAgent && (
          <Text size="xs" c="dimmed">
            waiting
          </Text>
        )}
        <Text size="xs" c="dimmed" ml="auto">
          {formatTime(message.createdAt)}
        </Text>
      </Group>
      {isAgent ? (
        <MarkdownPreview source={message.body} />
      ) : (
        <Text size="sm" style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
          {message.body}
        </Text>
      )}
      {isAgent && drewVersion !== null && (
        <UnstyledButton onClick={() => onShowVersion(drewVersion)} mt={4}>
          <Text size="xs" c="var(--app-primary)">
            Drew version {drewVersion}
          </Text>
        </UnstyledButton>
      )}
    </article>
  );
}

export function PageChat({
  projectId,
  page,
  messages,
  canvasVersion,
  canWrite,
  draft,
  onShowVersion,
  onHighlight,
}: {
  projectId: number;
  page: Page;
  messages: PageMessage[];
  canvasVersion: number | null;
  canWrite: boolean;
  draft: ReturnType<typeof useNoteDraft>;
  onShowVersion: (n: number) => void;
  onHighlight: (anchor: CanvasAnchor) => void;
}) {
  const { notes, note: text, setNote: setText, changeNote, removeNote, clear } = draft;
  const [sending, setSending] = useState(false);
  const transcriptRef = useRef<HTMLDivElement>(null);
  const chatOpen = page.live && page.chatEnabled;

  useEffect(() => {
    const el = transcriptRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [messages.length]);

  const incomplete = notes.some((n) => needsText(n.label) && !n.text.trim());
  const canSend = chatOpen && (text.trim() !== '' || notes.length > 0) && !incomplete;

  const post = (body: string, comments: PendingNote[], onSent: () => void) => {
    setSending(true);
    router.post(
      messagesCompanyProjectPagePath(projectId, page.id),
      {
        text: body,
        notes: comments.map(({ label, text: noteText, anchor }) => ({ label, text: noteText.trim(), anchor })),
        canvas_version: canvasVersion,
      },
      {
        preserveScroll: true,
        preserveState: true,
        // A refusal (chat turned off meanwhile, too long) is a redirect with an alert: the draft stays.
        onSuccess: (visit) => {
          const flash = (visit.props as { flash?: { alert?: unknown } }).flash;
          if (typeof flash?.alert !== 'string') onSent();
        },
        onFinish: () => setSending(false),
      },
    );
  };

  const send = () => {
    if (canSend) post(text.trim(), notes, clear);
  };
  const sendAlone = (comment: PendingNote) => post('', [comment], () => removeNote(comment.key));

  const activity = canWrite ? chatActivity(page) : null;

  let hint: string | null = null;
  if (!page.live) hint = 'This page is not live, so its chat is closed.';
  else if (!page.chatEnabled) hint = 'Chat is off on this page. Turn it on in Settings.';

  return (
    <>
      <div ref={transcriptRef} className={classes.transcript} role="log" aria-label="Chat transcript">
        {messages.length === 0 ? (
          <Text size="sm" c="dimmed" ta="center" py="lg">
            No messages yet
          </Text>
        ) : (
          messages.map((message) => <MessageItem key={message.id} message={message} onShowVersion={onShowVersion} />)
        )}
      </div>
      {canWrite && (
        <div className={classes.composer}>
          <Stack gap={6}>
            <Text size="xs" c="dimmed" role="status" className={classes.activity}>
              {activity}
            </Text>
            {notes.length > 0 && (
              <Stack gap={4}>
                <Text size="xs" fw={600}>
                  {plural(notes.length, 'comment')} not sent yet
                </Text>
                <div className={classes.pendingComments}>
                  <PendingNotes
                    notes={notes}
                    noun="comment"
                    label="Comments not sent yet"
                    onChange={changeNote}
                    onRemove={removeNote}
                    onHighlight={onHighlight}
                    onSend={chatOpen ? sendAlone : undefined}
                    sending={sending}
                  />
                </div>
              </Stack>
            )}
            <Textarea
              aria-label="Message"
              placeholder={chatOpen ? 'Write to the page agent as yourself' : 'Chat is closed'}
              autosize
              minRows={2}
              maxRows={6}
              value={text}
              disabled={!chatOpen}
              onChange={(event) => setText(event.currentTarget.value)}
              onKeyDown={(event) => {
                if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
                  event.preventDefault();
                  send();
                }
              }}
            />
            <Group justify="space-between" gap="xs" wrap="nowrap">
              <Text size="xs" c="dimmed">
                {hint ??
                  (page.passwordAccess
                    ? 'Everyone with the password sees this conversation.'
                    : 'Everyone who can open the page in Flow sees this conversation.')}
              </Text>
              <Button
                size="xs"
                style={{ flexShrink: 0 }}
                leftSection={<IconSend size={14} />}
                onClick={send}
                loading={sending}
                disabled={!canSend}
              >
                {notes.length > 0 ? `Send (${plural(notes.length, 'comment')})` : 'Send'}
              </Button>
            </Group>
          </Stack>
        </div>
      )}
    </>
  );
}
