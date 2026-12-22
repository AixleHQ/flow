import { Head, Link, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Badge, Button, Group, SegmentedControl, Select, Stack, Tabs, Text } from '@mantine/core';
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
import { useEffect, useRef, useState } from 'react';

import type { Page, PageMessage, PageReview, PageReviewSubmission, PageVersion, Project } from '@/types/generated';

import { notifyApiFailure } from 'shared/lib/apiFetch';
import { canvasLinkSuffix, frameableCanvasUrl } from 'shared/lib/canvasFrame';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { type CanvasAnchor, noteFromCanvas } from 'shared/resources/reviews/canvasMessages';
import { CanvasViewControls } from 'shared/resources/reviews/CanvasViewControls';
import { chatDraftKey, useNoteDraft } from 'shared/resources/reviews/noteDraft';
import { ReviewNote } from 'shared/resources/reviews/ReviewNote';
import { ReviewSubmissionList } from 'shared/resources/reviews/ReviewSubmissionList';
import { type CanvasDocument, useCanvasDocuments } from 'shared/resources/reviews/useCanvasDocuments';
import {
  companyProjectPagePath,
  companyProjectPagesPath,
  companyProjectReviewPath,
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
import { PageChat } from './PageChat';
import { requestPagePassword } from './pagePassword';
import classes from './PageScreen.module.css';
import { type PageReach, PageSettingsDrawer } from './PageSettingsDrawer';
import { chatStatus, pageState, RUNNING_STATUSES, type SetupStep } from './pageStatus';

type OpenReview = PageReview & { submissions: PageReviewSubmission[] };

interface Props extends SharedProps {
  project: Project;
  page: Page;
  messages: PageMessage[];
  versions: PageVersion[];
  canvasVersion: number | null;
  canvasUrl: string | null;
  canvasOrigin: string;
  documents: CanvasDocument[];
  openReview: OpenReview | null;
  reach: PageReach | null;
  steps?: SetupStep[];
  expiryDays: number;
  cableStream: string;
}

const LIVE_PROPS = ['page', 'messages', 'versions', 'open_review', 'canvas_version', 'canvas_url', 'documents'];
const visit = { preserveScroll: true, preserveState: true } as const;

function ReviewPanel({
  projectId,
  review,
  onHighlight,
}: {
  projectId: number;
  review: OpenReview;
  onHighlight: (anchor: CanvasAnchor) => void;
}) {
  return (
    <div className={classes.reviewPanel}>
      <Stack gap="sm">
        <Group justify="space-between" gap="xs">
          <Text size="sm" fw={600}>
            Open review of version {review.pageVersion}
          </Text>
          <Anchor component={Link} href={companyProjectReviewPath(projectId, review.id)} size="sm">
            Review it
          </Anchor>
        </Group>
        {review.gated && review.boardTaskNumber !== null && (
          <Badge variant="outline" color="orange" tt="none" w="fit-content">
            Holds task #{review.boardTaskNumber}
          </Badge>
        )}
        {review.note && <ReviewNote source={review.note} />}
        <ReviewSubmissionList submissions={review.submissions} onHighlight={onHighlight} />
      </Stack>
    </div>
  );
}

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
    openReview,
    reach,
    steps,
    expiryDays,
    cableStream,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [copying, setCopying] = useState(false);
  const [tab, setTab] = useState<string | null>('chat');
  const [requestedView, setRequestedView] = useState<'canvas' | 'app'>('canvas');
  const [appOpened, setAppOpened] = useState(false);
  const [appReload, setAppReload] = useState(0);
  const hasCanvas = page.latestVersion > 0;
  const view = page.app && (!hasCanvas || requestedView === 'app') ? 'app' : 'canvas';
  const focusCanvas = useRef(false);

  // A refresh re-signs the canvas URL; keep the frame on its address until the version changes,
  // so a chat message does not reload the drawing under the reader.
  const [frame, setFrame] = useState({ version: canvasVersion, url: canvasUrl, documents });
  if (frame.version !== canvasVersion || (frame.url === null) !== (canvasUrl === null)) {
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

  // The canvas's own controls (flow.send / choose / set) write to the chat as this member at once,
  // marked "via canvas"; a comment waits in the chat until the member sends their message, so a
  // round of comments makes one redraw (docs/design/interactive-pages.md §6.5).
  const chatOpen = canExecute && page.live && page.chatEnabled;
  const showSide = page.chatEnabled || messages.length > 0 || openReview !== null;
  const draft = useNoteDraft(chatDraftKey(currentUser?.id, page.id), { active: chatOpen });
  const { addNote } = draft;
  const [commenting, setCommenting] = useState(false);
  const canComment = chatOpen && view === 'canvas' && frameUrl !== null;
  const commentMode = commenting && canComment;
  useEffect(() => {
    if (!chatOpen) return;
    const onMessage = (event: MessageEvent) => {
      const source = iframeRef.current?.contentWindow;
      if (!source || event.source !== source || event.origin !== canvasOrigin) return;
      const text = chatTextFromCanvas(event.data);
      if (text) {
        router.post(
          messagesCompanyProjectPagePath(project.id, page.id),
          { text, canvas_version: canvasVersion, via: 'canvas' },
          { preserveScroll: true, preserveState: true },
        );
        return;
      }
      const comment = noteFromCanvas(event.data);
      if (!comment) return;
      addNote(placeNote(comment));
      setTab('chat');
    };
    window.addEventListener('message', onMessage);
    return () => window.removeEventListener('message', onMessage);
  }, [chatOpen, canvasOrigin, canvasVersion, project.id, page.id, addNote, placeNote]);

  const postToCanvas = (message: object) => iframeRef.current?.contentWindow?.postMessage(message, canvasOrigin);
  useEffect(() => {
    iframeRef.current?.contentWindow?.postMessage({ type: 'flow:comment-mode', on: commentMode }, canvasOrigin);
  }, [commentMode, canvasOrigin]);

  const chat = chatStatus(page);
  const state = pageState(page);

  const showVersion = (n: number) => {
    setRequestedView('canvas');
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
                      {canvasVersion ? `Version ${canvasVersion} of ${page.latestVersion}` : 'No version yet'}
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
                    />
                  )}
                  {view === 'app' && !hasCanvas && (
                    <Text size="xs" c="dimmed">
                      Live app
                    </Text>
                  )}
                  {commentMode && (
                    <Text size="xs" c="dimmed">
                      Click an element or select text to comment on it.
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
                  <Group gap="xs" wrap="nowrap">
                    {canComment && (
                      <Button
                        variant={commentMode ? 'filled' : 'default'}
                        size="xs"
                        leftSection={<IconMessageCircle size={14} />}
                        aria-pressed={commentMode}
                        onClick={() => setCommenting((on) => !on)}
                      >
                        Comment
                      </Button>
                    )}
                    {versions.length > 0 && (
                      <Select
                        aria-label="Version"
                        size="xs"
                        w={180}
                        data={versionOptions}
                        value={canvasVersion ? String(canvasVersion) : null}
                        onChange={(value) => value && showVersion(Number(value))}
                        allowDeselect={false}
                      />
                    )}
                  </Group>
                )}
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
                  if (commentMode) postToCanvas({ type: 'flow:comment-mode', on: true });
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
            <aside className={classes.side} aria-label="Chat">
              <Tabs value={tab} onChange={setTab} classNames={{ root: classes.sideTabs, panel: classes.sidePanel }}>
                <Tabs.List>
                  <Tabs.Tab value="chat">Chat</Tabs.Tab>
                  {openReview && <Tabs.Tab value="review">Review ({openReview.submissions.length})</Tabs.Tab>}
                </Tabs.List>
                <Tabs.Panel value="chat">
                  <PageChat
                    projectId={project.id}
                    page={page}
                    messages={messages}
                    canvasVersion={canvasVersion}
                    canWrite={canExecute}
                    draft={draft}
                    onShowVersion={showVersion}
                    onHighlight={(anchor) => {
                      setRequestedView('canvas');
                      canvasView.highlight(anchor);
                    }}
                  />
                </Tabs.Panel>
                {openReview && (
                  <Tabs.Panel value="review">
                    <ReviewPanel
                      projectId={project.id}
                      review={openReview}
                      onHighlight={(anchor) => {
                        setRequestedView('canvas');
                        canvasView.highlight(anchor);
                      }}
                    />
                  </Tabs.Panel>
                )}
              </Tabs>
            </aside>
          )}
        </div>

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
