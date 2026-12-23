import { Head, Link, router, usePage } from '@inertiajs/react';
import { Alert, Button, Group, Modal, SegmentedControl, Select, Stack, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import {
  IconAlertTriangle,
  IconBrowser,
  IconChevronLeft,
  IconMessageCircle,
  IconCopy,
  IconPlayerPause,
  IconPlayerPlay,
  IconRefresh,
  IconSettings,
} from '@tabler/icons-react';
import { useEffect, useMemo, useRef, useState } from 'react';

import type { Page, PageMessage, PageVersion, Project } from '@/types/generated';

import { notifyApiFailure } from 'shared/lib/apiFetch';
import { canvasLinkSuffix, frameableCanvasUrl } from 'shared/lib/canvasFrame';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { type CanvasAnchor, type CanvasNote, noteFromCanvas } from 'shared/resources/reviews/canvasMessages';
import { CanvasViewControls } from 'shared/resources/reviews/CanvasViewControls';
import { pageDraftKey, useNoteDraft } from 'shared/resources/reviews/noteDraft';
import { REVIEW_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { type CanvasDocument, PAGE_VIEW, useCanvasDocuments } from 'shared/resources/reviews/useCanvasDocuments';
import {
  chatCompanyProjectPagePath,
  companyProjectPagePath,
  companyProjectPagesPath,
  messagesCompanyProjectPagePath,
  pageLinkPath,
  suspendCompanyProjectPagePath,
  wakeCompanyProjectPagePath,
} from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { persistentProjectLayoutNoPadding, setPageLayout } from '../ProjectLayout';

import { chatTextFromCanvas } from './canvasChat';
import { PageAppFrame } from './PageAppFrame';
import { PageDiscussion } from './PageDiscussion';
import { requestPagePassword } from './pagePassword';
import classes from './PageScreen.module.css';
import { type PageReach, PageSettingsDrawer } from './PageSettingsDrawer';
import { chatStatus, pageState, RUNNING_STATUSES, type SetupStep } from './pageStatus';
import { canvasMarks, pageStream, type ShownReview } from './pageStream';
import { notesParam, postDraft } from './postDraft';
import { isAtWork, type ReviewWork } from './reviewOutcome';

interface Props extends SharedProps {
  project: Project;
  page: Page;
  messages: PageMessage[];
  versions: PageVersion[];
  canvasVersion: number | null;
  canvasUrl: string | null;
  canvasOrigin: string;
  documents: CanvasDocument[];
  reviews: ShownReview[];
  reviewWork: ReviewWork | null;
  reach: PageReach | null;
  steps?: SetupStep[];
  expiryDays: number;
  cableStream: string;
}

const LIVE_PROPS = [
  'page',
  'messages',
  'versions',
  'reviews',
  'review_work',
  'canvas_version',
  'canvas_url',
  'documents',
];
const WORK_POLL_MS = 10_000;
// How long after a review closed a run on its feedback is still expected to start.
const WORK_EXPECTED_MS = 10 * 60_000;
const visit = { preserveScroll: true, preserveState: true } as const;

const PageScreen = () => {
  const {
    currentUser,
    project,
    page,
    messages,
    versions,
    canvasVersion,
    canvasUrl,
    canvasOrigin,
    documents,
    reviews,
    reviewWork,
    reach,
    steps,
    expiryDays,
    cableStream,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const [focusReview] = useState(() => Number(new URLSearchParams(window.location.search).get('review')) || null);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [copying, setCopying] = useState(false);
  const [requestedView, setRequestedView] = useState<'canvas' | 'app'>('canvas');
  const [appOpened, setAppOpened] = useState(false);
  const [appReload, setAppReload] = useState(0);
  const hasCanvas = page.latestVersion > 0;
  const view = page.app && (!hasCanvas || requestedView === 'app') ? 'app' : 'canvas';
  const focusCanvas = useRef(false);
  const review = reviews.find((r) => r.state === 'open') ?? null;
  const draft = useNoteDraft(pageDraftKey(currentUser?.id, page.id), { active: canExecute });
  const { addNote, notes } = draft;

  // A refresh re-signs the canvas URL; keep the frame on its address until the version changes,
  // so a chat message does not reload the drawing under the reader. A version published while the
  // member has unsent notes waits for them: the notes are about the one they are reading.
  const [frame, setFrame] = useState({ version: canvasVersion, url: canvasUrl, documents });
  const [accepted, setAccepted] = useState(canvasVersion);
  const published = frame.version !== null && canvasVersion !== null && canvasVersion > frame.version;
  const held = published && notes.length > 0 && accepted !== canvasVersion;
  if (!held && (frame.version !== canvasVersion || (frame.url === null) !== (canvasUrl === null))) {
    setFrame({ version: canvasVersion, url: canvasUrl, documents });
  }
  const frameUrl = frameableCanvasUrl(frame.url, canvasOrigin);
  const linkSuffix = canvasLinkSuffix(window.location);
  const iframeRef = useRef<HTMLIFrameElement>(null);
  const canvasView = useCanvasDocuments({
    frameRef: iframeRef,
    canvasOrigin,
    pageUrl: frameUrl && frameUrl + linkSuffix,
    documents: frame.documents,
  });
  const { placeNote } = canvasView;

  useInertiaCableStream(cableStream, { only: LIVE_PROPS });

  useEffect(() => {
    if (view !== 'canvas' || !focusCanvas.current) return;
    focusCanvas.current = false;
    iframeRef.current?.focus();
  }, [view]);

  const showView = (next: string) => {
    if (next === 'app') setAppOpened(true);
    else focusCanvas.current = true;
    setRequestedView(next === 'app' ? 'app' : 'canvas');
  };

  // Nothing tells the page that a run started or ended, so while one is expected it asks.
  const closedAt = reviewWork && reviews[0]?.closedAt;
  const working = isAtWork(reviewWork);
  useEffect(() => {
    if (!closedAt) return;
    const timer = setInterval(() => {
      if (document.hidden || (!working && Date.now() - Date.parse(closedAt) > WORK_EXPECTED_MS)) return;
      router.reload({ only: ['reviews', 'review_work'] });
    }, WORK_POLL_MS);
    return () => clearInterval(timer);
  }, [closedAt, working]);

  // A question about a place goes to the agent at once while chat is on. Any other note waits: for
  // the member to finish the open review, or to send their message, so a round of comments makes
  // one redraw. Without a review the canvas's own controls (flow.send / choose / set) write to the
  // chat at once, marked "via canvas" (docs/design/interactive-pages.md §6.5).
  const chatOpen = canExecute && page.live && page.chatEnabled;
  const reviewing = canExecute && review !== null;
  const showSide = page.chatEnabled || messages.length > 0 || reviews.length > 0 || notes.length > 0;
  const canComment = (chatOpen || reviewing) && view === 'canvas' && frameUrl !== null;
  const canAsk = chatOpen || (reviewing && page.live && 'confirm');
  const [question, setQuestion] = useState<CanvasNote | null>(null);
  const [asking, setAsking] = useState(false);
  // Reviewing is commenting, so the mode starts on with a review; the member's choice holds until
  // the next one.
  const [choice, setChoice] = useState<{ review: number | null; on: boolean } | null>(null);
  const reviewId = review?.id ?? null;
  const commentMode = canComment && (choice?.review === reviewId ? choice.on : reviewing);
  const frameVersion = frame.version;
  useEffect(() => {
    if (!chatOpen && !reviewing) return;
    const onMessage = (event: MessageEvent) => {
      const source = iframeRef.current?.contentWindow;
      if (!source || event.source !== source || event.origin !== canvasOrigin) return;
      const text = reviewing ? null : chatTextFromCanvas(event.data);
      if (text) {
        router.post(
          messagesCompanyProjectPagePath(project.id, page.id),
          { text, canvas_version: frameVersion, via: 'canvas' },
          { preserveScroll: true, preserveState: true },
        );
        return;
      }
      const proposed = noteFromCanvas(event.data);
      if (!proposed) return;
      const note = placeNote(proposed);
      if (note.label !== 'question' || !note.anchor || !canAsk) addNote(note);
      else if (canAsk === 'confirm') setQuestion(note);
      else {
        postDraft(
          messagesCompanyProjectPagePath(project.id, page.id),
          { text: '', notes: notesParam([note]), canvas_version: frameVersion },
          { onRefused: () => addNote(note) },
        );
      }
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [chatOpen, reviewing, canAsk, canvasOrigin, frameVersion, project.id, page.id, addNote, placeNote]);

  const keepQuestion = () => {
    if (question) addNote(question);
    setQuestion(null);
  };
  const turnChatOnAndAsk = () => {
    if (!question) return;
    setAsking(true);
    const refused = () => {
      keepQuestion();
      setAsking(false);
    };
    postDraft(
      chatCompanyProjectPagePath(project.id, page.id),
      { enabled: true },
      {
        onSent: () =>
          postDraft(
            messagesCompanyProjectPagePath(project.id, page.id),
            { text: '', notes: notesParam([question]), canvas_version: frameVersion },
            {
              onSent: () => {
                setQuestion(null);
                setAsking(false);
              },
              onRefused: refused,
            },
          ),
        onRefused: refused,
      },
    );
  };

  const stream = useMemo(() => pageStream(messages, reviews), [messages, reviews]);
  const file = canvasView.current === PAGE_VIEW ? null : canvasView.current;
  const canvasState = useMemo(
    () => [
      { type: 'flow:comment-mode', on: commentMode, review: reviewing, ask: canAsk },
      { type: 'flow:marks', marks: canvasMarks(stream, notes, { version: frameVersion, file }) },
    ],
    [commentMode, reviewing, canAsk, stream, notes, frameVersion, file],
  );
  useEffect(() => {
    canvasState.forEach((message) => iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin));
  }, [canvasState, canvasOrigin]);

  const noteCounts: Record<string, number> = {};
  for (const n of notes) {
    const on = n.anchor?.file ?? PAGE_VIEW;
    noteCounts[on] = (noteCounts[on] ?? 0) + 1;
  }

  const chat = chatStatus(page);
  const state = pageState(page);
  const verdict = reviewWork && reviews[0]?.verdict ? REVIEW_VERDICTS[reviews[0].verdict] : null;

  const showVersion = (n: number) => {
    setRequestedView('canvas');
    setAccepted(n);
    router.get(
      `${companyProjectPagePath(project.id, page.id)}${linkSuffix}`,
      n === page.latestVersion ? {} : { v: n },
      {
        ...visit,
        only: ['canvas_version', 'canvas_url', 'documents'],
      },
    );
  };

  const copyLink = async () => {
    setCopying(true);
    try {
      const link = page.passwordAccess
        ? (await requestPagePassword(project.id, page.id)).link
        : `${window.location.origin}${pageLinkPath(page.publicId)}`;
      await navigator.clipboard.writeText(link);
      notifications.show({
        color: 'green',
        message: page.passwordAccess ? 'Link with password copied' : 'Link copied',
      });
    } catch (error) {
      notifyApiFailure(error, 'The link could not be copied. Settings shows it.');
    } finally {
      setCopying(false);
    }
  };

  const versionOptions = versions.map((v) => ({
    value: String(v.number),
    label: v.number === page.latestVersion ? `Version ${v.number} (latest)` : `Version ${v.number}`,
  }));

  return (
    <>
      <Head title={`${page.title} — ${project.name}`} />
      <div className={classes.root}>
        <header className={classes.header}>
          <Group gap="sm" wrap="nowrap" style={{ minWidth: 0 }}>
            <Button
              component={Link}
              href={companyProjectPagesPath(project.id)}
              variant="subtle"
              size="xs"
              leftSection={<IconChevronLeft size={14} />}
            >
              Pages
            </Button>
            <Stack gap={2} style={{ minWidth: 0 }}>
              <Group gap="xs" wrap="nowrap">
                <Text component="h1" fw={600} size="md" truncate m={0}>
                  {page.title}
                </Text>
                {review && <StatusBadge tone="warning">Needs review</StatusBadge>}
                {!review && verdict && <StatusBadge tone={verdict.tone}>{verdict.label}</StatusBadge>}
                <StatusBadge tone={chat.tone}>{chat.label}</StatusBadge>
                {state.label !== 'Live' && <StatusBadge tone={state.tone}>{state.label}</StatusBadge>}
              </Group>
              <Text size="xs" c="dimmed" truncate>
                {page.ownerName ? `Runs as ${page.ownerName}` : 'Nobody has turned chat on yet'}
                {page.chatEnabled && ' · holds one worker while its session runs'}
              </Text>
            </Stack>
          </Group>
          <Group gap="xs" wrap="nowrap">
            {canExecute && RUNNING_STATUSES.includes(page.chatStatus) && (
              <Button
                variant="default"
                size="xs"
                leftSection={<IconPlayerPause size={14} />}
                onClick={() => router.post(suspendCompanyProjectPagePath(project.id, page.id), {}, visit)}
              >
                Suspend
              </Button>
            )}
            {canExecute &&
              (page.chatStatus === 'suspended' || (page.chatStatus === 'none' && page.chatEnabled && page.live)) && (
                <Button
                  variant="default"
                  size="xs"
                  leftSection={<IconPlayerPlay size={14} />}
                  onClick={() => router.post(wakeCompanyProjectPagePath(project.id, page.id), {}, visit)}
                >
                  {page.chatStatus === 'none' ? 'Start' : 'Wake'}
                </Button>
              )}
            {canExecute && (
              <Button
                variant="default"
                size="xs"
                leftSection={<IconCopy size={14} />}
                onClick={copyLink}
                loading={copying}
              >
                {page.passwordAccess ? 'Copy link with password' : 'Copy link'}
              </Button>
            )}
            <Button
              variant="default"
              size="xs"
              leftSection={<IconSettings size={14} />}
              onClick={() => setSettingsOpen(true)}
            >
              Settings
            </Button>
          </Group>
        </header>

        {page.state === 'paused' && (
          <Alert
            color="yellow"
            variant="light"
            radius={0}
            icon={<IconAlertTriangle size={16} />}
            title="The page is paused"
            style={{ flexShrink: 0 }}
          >
            <Group justify="space-between" wrap="nowrap" gap="md">
              <Text size="sm">
                {page.pausedReason ?? 'Its agent stopped.'} Visitors can read the page; the chat waits.
              </Text>
              {canExecute && (
                <Button
                  size="xs"
                  variant="default"
                  onClick={() => router.patch(companyProjectPagePath(project.id, page.id), { state: 'enabled' }, visit)}
                >
                  Turn back on
                </Button>
              )}
            </Group>
          </Alert>
        )}

        <div className={classes.body}>
          <section className={classes.canvas} aria-label="Canvas">
            {(hasCanvas || page.app) && (
              <div className={classes.canvasBar}>
                <Group gap="sm" wrap="nowrap">
                  {page.app && hasCanvas && (
                    <SegmentedControl
                      aria-label="View"
                      size="xs"
                      value={view}
                      onChange={showView}
                      data={[
                        { value: 'canvas', label: 'Canvas' },
                        { value: 'app', label: 'App' },
                      ]}
                    />
                  )}
                  {view === 'canvas' && hasCanvas && (
                    <Text size="xs" c="dimmed">
                      {frameVersion ? `Version ${frameVersion} of ${page.latestVersion}` : 'No version yet'}
                    </Text>
                  )}
                  {view === 'canvas' && frameUrl && (
                    <CanvasViewControls
                      documents={frame.documents}
                      current={canvasView.current}
                      onShow={canvasView.show}
                      annotations={canvasView.annotations}
                      clean={canvasView.clean}
                      onClean={canvasView.showClean}
                      noteCounts={noteCounts}
                    />
                  )}
                  {view === 'app' && !hasCanvas && (
                    <Text size="xs" c="dimmed">
                      Live app
                    </Text>
                  )}
                </Group>

                {view === 'app' && page.appAvailable && (
                  <Button
                    variant="default"
                    size="xs"
                    leftSection={<IconRefresh size={14} />}
                    onClick={() => setAppReload((n) => n + 1)}
                  >
                    Reload app
                  </Button>
                )}
                {view === 'canvas' && (
                  <Group gap="xs" wrap="nowrap" justify="flex-end" style={{ flex: 1, minWidth: 0 }}>
                    {canComment && (
                      <Button
                        variant={commentMode ? 'light' : 'default'}
                        size="xs"
                        leftSection={<IconMessageCircle size={14} />}
                        aria-pressed={commentMode}
                        style={{ flexShrink: 0 }}
                        onClick={() => setChoice({ review: reviewId, on: !commentMode })}
                      >
                        Comment
                      </Button>
                    )}
                    {versions.length > 0 && (
                      <Select
                        aria-label="Version"
                        size="xs"
                        style={{ flex: '0 1 180px', minWidth: 0 }}
                        data={versionOptions}
                        value={frameVersion ? String(frameVersion) : null}
                        onChange={(value) => value && showVersion(Number(value))}
                        allowDeselect={false}
                      />
                    )}
                  </Group>
                )}
              </div>
            )}
            {held && (
              <div className={classes.offer} role="status">
                <Text size="sm" fw={600}>
                  Version {canvasVersion} is ready
                </Text>
                <Text size="xs" c="dimmed">
                  Your notes are about version {frameVersion}.
                </Text>
                <Button size="xs" onClick={() => setAccepted(canvasVersion)}>
                  Show version {canvasVersion}
                </Button>
                <Button size="xs" variant="default" onClick={() => frameVersion && showVersion(frameVersion)}>
                  Stay on {frameVersion}
                </Button>
              </div>
            )}
            {frameUrl && canvasView.src ? (
              <iframe
                ref={iframeRef}
                src={canvasView.src}
                hidden={view !== 'canvas'}
                title={
                  canvasView.shownDocument ? `${canvasView.shownDocument.name} — document` : `${page.title} — canvas`
                }
                sandbox="allow-scripts allow-same-origin"
                className={classes.frame}
                onLoad={() => {
                  canvasState.forEach((message) =>
                    iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin),
                  );
                  canvasView.onLoad();
                }}
              />
            ) : (
              view === 'canvas' && (
                <div className={classes.empty}>
                  <EmptyState
                    icon={<IconBrowser size={22} />}
                    title={page.chatEnabled ? 'Nothing to show yet' : 'Nothing published yet'}
                    description={
                      page.chatEnabled
                        ? 'The page agent answers in the chat. It draws here, or opens its app, when a message or its step asks.'
                        : 'A step publishes a version with page_publish, or turn chat on and ask the agent to draw one.'
                    }
                  />
                </div>
              )
            )}
            {page.app && (appOpened || view === 'app') && (
              <PageAppFrame projectId={project.id} page={page} active={view === 'app'} reload={appReload} />
            )}
          </section>

          {showSide && (
            <aside className={classes.side} aria-label="Discussion">
              <PageDiscussion
                projectId={project.id}
                page={page}
                stream={stream}
                reviews={reviews}
                work={reviewWork}
                version={frameVersion}
                canExecute={canExecute}
                canComment={canComment}
                draft={draft}
                focusReview={focusReview}
                onHighlight={(anchor: CanvasAnchor) => {
                  setRequestedView('canvas');
                  canvasView.highlight(anchor);
                }}
                onShowVersion={showVersion}
              />
            </aside>
          )}
        </div>

        <Modal opened={question !== null} onClose={keepQuestion} title="Chat is off on this page">
          <Stack gap="md">
            <Text size="sm">
              To answer, the agent needs the page&apos;s chat. Turning it on runs the page agent as you; it holds one
              worker while its session runs, and everyone who can open the page can write to it.
            </Text>
            <Group justify="flex-end" gap="xs">
              <Button variant="default" onClick={keepQuestion} disabled={asking}>
                Add to review
              </Button>
              <Button onClick={turnChatOnAndAsk} loading={asking}>
                Turn chat on and ask
              </Button>
            </Group>
          </Stack>
        </Modal>

        <PageSettingsDrawer
          opened={settingsOpen}
          onClose={() => setSettingsOpen(false)}
          projectId={project.id}
          page={page}
          steps={steps ?? []}
          reach={reach}
          canEdit={canExecute}
          expiryDays={expiryDays}
        />
      </div>
    </>
  );
};

setPageLayout(PageScreen, persistentProjectLayoutNoPadding);

export default PageScreen;
