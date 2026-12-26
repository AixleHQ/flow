import { router } from '@inertiajs/react';
import { Anchor } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import {
  createContext,
  type ReactNode,
  type SetStateAction,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';

import { apiFetch } from 'shared/lib/apiFetch';
import {
  companyGettingStartedBuildWithAiPath,
  companyGettingStartedPath,
  companyProductTourPath,
  companyProjectWorkflowRunPath,
  companyProjectsPath,
  mcpProfilePath,
  profilePath,
  templatesPath,
} from 'shared/routes';

import { createDriverHighlighter, type Highlight, type TourHighlighter } from './highlighter';
import { fetchLatestRun, fetchRunStatus, type RunStatus, signInAgainPath } from './runStatus';
import { EXPAND_SIDEBAR_EVENT } from './sidebarEvent';
import { TourModal } from './TourModal';
import { TourRunIndicator } from './TourRunIndicator';
import {
  findStep,
  firstStepId,
  nextStepId,
  RUN_APPEARS_MS,
  RUN_RESULT_STEP,
  stepBody,
  stepPosition,
  stepTargetSelector,
  type TourContext,
  type TourStep,
  type TourVariant,
} from './tours';
import { readStoredTour, type StoredTour, type WatchedRun, writeStoredTour } from './tourStorage';
import { tourSelector, waitForSelector } from './waitForTarget';

/** The part of an Inertia page the tour reads. */
export interface TourPage {
  component: string;
  props: Record<string, unknown>;
}

export interface PausedTour {
  variant: TourVariant;
  step: number;
  total: number;
}

export interface ProductTourApi {
  /** A tour is on screen: started and not paused. */
  active: boolean;
  paused: PausedTour | null;
  start: (variant: TourVariant) => void;
  /** Takes the member back to the page they paused on and goes on from the same step. */
  resume: () => void;
  /** Records the tour as finished without taking it, which also ends Getting started. */
  dismiss: (variant: TourVariant) => void;
}

const RUN_PAGE = 'Projects/WorkflowRuns/ShowPage';
// The pages the tour takes its project from: the install it just made, and the project's pages after.
const CAPTURE_PAGES = ['Projects/TemplateInstalls/ShowPage', 'Projects/Board/BoardPage', RUN_PAGE];
const RUN_WATCH_LIMIT_MS = 15 * 60 * 1000;
// An `appear` step waits for the member, however long they take.
const APPEAR_WAIT_MS = 24 * 60 * 60 * 1000;
// How often a `follow-run` step asks whether the trigger has created the card's run.
const FOLLOW_INTERVAL_MS = 2000;

const ProductTourContext = createContext<ProductTourApi | null>(null);

const idOf = (value: unknown): number | null => {
  const id = (value as { id?: unknown } | null | undefined)?.id;
  return typeof id === 'number' ? id : null;
};

const hasAgent = (page: TourPage | null) =>
  ((page?.props.currentUser as { configuredAgents?: unknown[] } | null | undefined)?.configuredAgents?.length ?? 0) > 0;

const firstProjectId = (page: TourPage | null) => {
  const projects = page?.props.projects;
  return Array.isArray(projects) ? idOf(projects[0]) : null;
};

const feedbackEnabled = (page: TourPage | null) =>
  Boolean((page?.props.settings as { feedbackEnabled?: boolean } | null | undefined)?.feedbackEnabled);

// The member and company a stored tour belongs to.
function ownerOf(page: TourPage | null): string | null {
  const user = page?.props.currentUser as { id?: unknown; currentCompany?: { id?: unknown } | null } | null | undefined;
  const companyId = user?.currentCompany?.id;
  return typeof user?.id === 'number' && typeof companyId === 'number' ? `${user.id}:${companyId}` : null;
}

interface TourState {
  owner: string | null;
  tour: StoredTour | null;
  watched: WatchedRun | null;
}

function loadState(page: TourPage | null): TourState {
  const owner = ownerOf(page);
  const stored = readStoredTour(owner);
  if (!stored.tour) return { owner, ...stored };
  const { pendingStepId, ...resumed } = stored.tour;
  return { owner, watched: stored.watched, tour: page ? arriveAt(resumed, page, pendingStepId) : resumed };
}

// Takes the pending step once its page is there, and the ids the tour needs from the page. The same
// object when nothing changed: live pages reload their props, and each reload is a navigate event.
function arriveAt(tour: StoredTour, page: TourPage, pendingStepId: string | null | undefined): StoredTour {
  if (tour.pausedAt) return tour;
  const moved =
    pendingStepId && findStep(tour.variant, pendingStepId)?.page === page.component
      ? { ...tour, stepId: pendingStepId }
      : tour;
  return withCapturedIds(moved, page);
}

function withCapturedIds(tour: StoredTour, page: TourPage): StoredTour {
  if (!CAPTURE_PAGES.includes(page.component)) return tour;

  const projectId = idOf(page.props.project) ?? tour.projectId;
  const runId = (page.component === RUN_PAGE ? idOf(page.props.run) : null) ?? tour.runId;
  return projectId === tour.projectId && runId === tour.runId ? tour : { ...tour, projectId, runId };
}

const pause = (ms: number, signal: AbortSignal) =>
  new Promise<void>((resolve) => {
    const timer = window.setTimeout(resolve, ms);
    signal.addEventListener('abort', () => {
      window.clearTimeout(timer);
      resolve();
    });
  });

const runFacts = (status: RunStatus | null) => ({
  runState: status?.state ?? null,
  runFinished: status?.finished ?? false,
  runLoginAgent: status?.auth_pause?.agent_type ?? null,
});

const numberIn = (element: Element | null, key: 'taskId' | 'taskNumber') => {
  const value = Number((element as HTMLElement | null)?.dataset[key]);
  return Number.isInteger(value) && value > 0 ? value : null;
};

async function recordFinished(variant: TourVariant): Promise<void> {
  // A failed write only means Getting started shows up once more after the next sign-in.
  await apiFetch(companyProductTourPath(), {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ variant }),
  }).catch(() => {});
}

interface ModalState {
  step: TourStep;
  tour: StoredTour;
  ctx: TourContext;
}

interface ProductTourProviderProps {
  /** The page the app booted with: Inertia announces only the visits after it. */
  initialPage: TourPage | null;
  highlighter?: TourHighlighter;
  targetTimeoutMs?: number;
  pollIntervalMs?: number;
  children: ReactNode;
}

/**
 * Runs the product tour (docs/design/product-tour.md). Mounted once around the Inertia app, the only
 * tree that outlives page visits: it follows the pages, waits for each step's `data-tour` target and
 * has the highlighter draw one step at a time.
 */
export function ProductTourProvider({
  initialPage,
  highlighter: injectedHighlighter,
  targetTimeoutMs = 5000,
  pollIntervalMs = 10_000,
  children,
}: ProductTourProviderProps) {
  const [page, setPage] = useState<TourPage | null>(initialPage);
  const [state, setState] = useState<TourState>(() => loadState(initialPage));
  const [modal, setModal] = useState<ModalState | null>(null);
  const { owner, tour, watched } = state;
  const setTour = useCallback(
    (update: SetStateAction<StoredTour | null>) =>
      setState((current) => ({
        ...current,
        tour: typeof update === 'function' ? update(current.tour) : update,
      })),
    [],
  );
  const setWatched = useCallback(
    (update: WatchedRun | null) => setState((current) => ({ ...current, watched: update })),
    [],
  );
  const pendingStepRef = useRef<string | null>(null);
  const highlighterRef = useRef<TourHighlighter | null>(injectedHighlighter ?? null);
  // The run's own "finished" toast stays quiet while the tour is on screen: the tour tells the member.
  const tourOnScreenRef = useRef(false);
  tourOnScreenRef.current = tour !== null && !tour.pausedAt;

  const highlighter = useCallback(() => {
    highlighterRef.current ??= createDriverHighlighter();
    return highlighterRef.current;
  }, []);

  useEffect(() => writeStoredTour(owner, { tour, watched }), [owner, tour, watched]);

  useEffect(
    () =>
      router.on('navigate', (event) => {
        const next: TourPage = { component: event.detail.page.component, props: event.detail.page.props };
        const pendingStepId = pendingStepRef.current;
        pendingStepRef.current = null;
        setState((current) => {
          // Another member signed in, or the member switched company: theirs is a different tour.
          if (ownerOf(next) !== current.owner) return loadState(next);
          return current.tour ? { ...current, tour: arriveAt(current.tour, next, pendingStepId) } : current;
        });
        setPage(next);
      }),
    [],
  );

  useEffect(() => () => highlighterRef.current?.clear(), []);

  const finish = useCallback(
    (variant: TourVariant) => {
      highlighter().clear();
      setTour(null);
      void recordFinished(variant);
    },
    [highlighter, setTour],
  );

  const start = useCallback(
    (variant: TourVariant) => {
      highlighter().clear();
      setTour({ variant, stepId: firstStepId(variant), projectId: null, runId: null });
      router.visit(companyProjectsPath());
    },
    [highlighter, setTour],
  );

  const pauseTour = useCallback(
    (current: StoredTour) => {
      highlighter().clear();
      setTour({ ...current, pendingStepId: null, pausedAt: window.location.pathname + window.location.search });
      notifications.show({
        id: 'product-tour-paused',
        title: 'Tour paused',
        // Long enough to reach the link in it; the default four seconds is not.
        autoClose: 10_000,
        message: (
          <>
            Pick it up where you left off from{' '}
            <Anchor
              component="button"
              type="button"
              size="sm"
              onClick={() => {
                notifications.hide('product-tour-paused');
                router.visit(companyGettingStartedPath());
              }}
            >
              Getting started
            </Anchor>{' '}
            or the user menu.
          </>
        ),
      });
    },
    [highlighter, setTour],
  );

  const resume = useCallback(() => {
    if (!tour?.pausedAt) return;
    const url = tour.pausedAt;
    notifications.hide('product-tour-paused');
    // Not before the visit ends: a visit to the page already open replaces its elements without a
    // navigate event, and a step started earlier stays on one that is gone, with the page dimmed.
    router.visit(url, { onFinish: () => setTour((current) => current && { ...current, pausedAt: null }) });
  }, [tour, setTour]);

  const dismiss = useCallback(
    (variant: TourVariant) => {
      highlighter().clear();
      setTour(null);
      void recordFinished(variant).then(() => router.visit(companyProjectsPath()));
    },
    [highlighter, setTour],
  );

  const advance = useCallback(
    (step: TourStep, current: StoredTour, ctx: TourContext) => {
      const nextId = nextStepId(current.variant, step, ctx);
      if (!nextId) {
        finish(current.variant);
        return;
      }
      const url = step.visitOnNext?.(ctx) ?? null;
      highlighter().clear();
      setTour({ ...current, stepId: nextId });
      if (url) router.visit(url);
    },
    [finish, highlighter, setTour],
  );

  const memberHasAgent = hasAgent(page);
  const memberFirstProjectId = firstProjectId(page);
  const memberFeedbackEnabled = feedbackEnabled(page);
  const component = page?.component ?? null;

  useEffect(() => {
    if (!tour || !component) return;
    if (tour.pausedAt) {
      highlighter().clear();
      return;
    }
    const step = findStep(tour.variant, tour.stepId);
    if (!step) {
      setTour(null);
      return;
    }
    highlighter().clear();
    if (step.page !== 'any' && step.page !== component) return;

    let cancelled = false;
    const aborter = new AbortController();
    let removeClickListener: (() => void) | null = null;
    let removeKeyListener: (() => void) | null = null;
    const { step: number, total } = stepPosition(tour.variant, step.id);
    const show = (highlight: Omit<Highlight, 'actions' | 'progress' | 'onClose'>, actions: Highlight['actions'] = []) =>
      highlighter().show({
        side: step.side,
        align: step.align,
        ...highlight,
        actions,
        progress: `${number} of ${total}`,
        onClose: () => pauseTour(tour),
      });
    const pageActions = (step.actions ?? []).map((action) => ({
      label: action.label,
      onClick: () => window.dispatchEvent(new CustomEvent(action.event, { detail: action.detail })),
    }));

    const present = async () => {
      let ctx: TourContext = {
        projectId: tour.projectId,
        runId: tour.runId,
        taskId: tour.taskId ?? null,
        taskNumber: tour.taskNumber ?? null,
        runState: null,
        runFinished: false,
        runLoginAgent: null,
        hasAgent: memberHasAgent,
        firstProjectId: memberFirstProjectId,
        feedbackEnabled: memberFeedbackEnabled,
      };
      if ((step.needsRunStatus || step.advance === 'run') && tour.projectId && tour.runId) {
        const status = await fetchRunStatus(tour.projectId, tour.runId);
        if (cancelled) return;
        ctx = { ...ctx, ...runFacts(status) };
      }

      if (step.advance === 'modal') {
        setModal({ step, tour, ctx });
        return;
      }

      if (step.needsAgent && !ctx.hasAgent) {
        show({
          element: document.querySelector(tourSelector('agent-nudge')) ?? undefined,
          title: 'Connect an agent to run',
          description:
            'Flow runs workflows with your AI agent. Connect one in your profile, then come back here to go on with the tour.',
          interactive: false,
          primary: {
            label: 'Open profile',
            onClick: () => {
              highlighter().clear();
              router.visit(profilePath());
            },
          },
        });
        return;
      }

      if (step.expandSidebar) window.dispatchEvent(new CustomEvent(EXPAND_SIDEBAR_EVENT));
      if (step.enterEvent) window.dispatchEvent(new CustomEvent(step.enterEvent));
      const selector = stepTargetSelector(step, ctx);
      if (selector && step.targetWaitMs && !document.querySelector(selector)) {
        show({ title: step.title, description: 'One moment…', interactive: false });
      }
      let element = selector
        ? await waitForSelector(selector, step.targetWaitMs ?? targetTimeoutMs, aborter.signal)
        : null;
      if (cancelled) return;

      if (selector && !element) {
        const nextId = nextStepId(tour.variant, step, ctx);
        const nextPage = nextId ? findStep(tour.variant, nextId)?.page : null;
        // Skipping only helps when the next step can be reached from here without the click.
        const canSkip =
          (step.advance !== 'click' && step.advance !== 'follow-run') || nextPage === 'any' || nextPage === component;
        show(
          { title: step.title, description: stepBody(step, ctx), interactive: false },
          canSkip ? [{ label: 'Skip this step', onClick: () => advance(step, tour, ctx) }] : [],
        );
        // A target behind a full page visit can land after the wait: the visit keeps the same tour, so
        // nothing re-runs this step, and the popover above dims the whole page.
        element = await waitForSelector(selector, APPEAR_WAIT_MS, aborter.signal);
        if (cancelled || !element) return;
        highlighter().clear();
      }

      if (element instanceof HTMLElement && step.openTarget?.(ctx)) element.click();

      const base = { element: element ?? undefined, title: step.title, description: stepBody(step, ctx) };

      if (step.advance === 'follow-run') {
        show({ ...base, interactive: false });
        const taskId = numberIn(element, 'taskId');
        const taskNumber = numberIn(element, 'taskNumber');
        const { projectId } = tour;
        if (!taskId || !projectId) return;
        const deadline = Date.now() + RUN_APPEARS_MS;
        while (!cancelled && Date.now() < deadline) {
          const run = await fetchLatestRun(projectId, taskId);
          if (cancelled) return;
          if (run?.id) {
            const runId = run.id;
            highlighter().clear();
            setTour({ ...tour, stepId: nextStepId(tour.variant, step, ctx) ?? tour.stepId, runId, taskId, taskNumber });
            setWatched({ projectId, runId, taskId, taskNumber, since: Date.now() });
            router.visit(companyProjectWorkflowRunPath(projectId, runId));
            return;
          }
          await pause(Math.min(FOLLOW_INTERVAL_MS, pollIntervalMs), aborter.signal);
        }
        if (!cancelled) {
          show({
            ...base,
            description: 'The run has not started. Open the card: its comments and Runs tab say why.',
            interactive: true,
          });
        }
        return;
      }

      if (step.advance === 'run') {
        const since = Date.now();
        const showWaiting = ({ runLoginAgent }: TourContext, description: string) =>
          show({
            ...base,
            description,
            interactive: false,
            primary: runLoginAgent
              ? { label: 'Sign in again', onClick: () => router.visit(signInAgainPath(runLoginAgent)) }
              : undefined,
          });
        if (!ctx.runFinished) showWaiting(ctx, stepBody(step, ctx));
        while (!cancelled && !ctx.runFinished && tour.projectId && tour.runId) {
          if (Date.now() - since > RUN_WATCH_LIMIT_MS) break;
          await pause(pollIntervalMs, aborter.signal);
          if (cancelled) return;
          const status = await fetchRunStatus(tour.projectId, tour.runId);
          if (cancelled) return;
          if (!status) continue;
          const pausedBefore = ctx.runLoginAgent;
          ctx = { ...ctx, ...runFacts(status) };
          if (!ctx.runFinished && ctx.runLoginAgent !== pausedBefore) showWaiting(ctx, stepBody(step, ctx));
        }
        if (cancelled) return;
        const finishedCtx = ctx;
        show({
          ...base,
          description: stepBody(step, finishedCtx),
          interactive: false,
          primary: {
            label: finishedCtx.runState === 'completed' ? 'Open it' : 'Next',
            onClick: () => advance(step, tour, finishedCtx),
          },
        });
        return;
      }

      if (step.advance === 'appear') {
        show({ ...base, interactive: true }, pageActions);
        const appeared = await waitForSelector(step.appears ?? '', APPEAR_WAIT_MS, aborter.signal);
        if (!cancelled && appeared) advance(step, tour, ctx);
        return;
      }
      if (step.advance !== 'click') {
        const last = step.advance === 'finish';
        show(
          {
            ...base,
            interactive: false,
            primary: {
              label: last ? 'Finish' : 'Next',
              onClick: () => (last ? finish(tour.variant) : advance(step, tour, ctx)),
            },
          },
          pageActions,
        );
        if (!last) {
          const onKey = (event: KeyboardEvent) => {
            if (event.key !== 'ArrowRight' || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
            if (event.target instanceof Element && event.target.closest('input, textarea, select, [contenteditable]')) {
              return;
            }
            event.preventDefault();
            advance(step, tour, ctx);
          };
          document.addEventListener('keydown', onKey);
          removeKeyListener = () => document.removeEventListener('keydown', onKey);
        }
        return;
      }

      show({ ...base, interactive: true }, pageActions);
      const clickKey = step.clickTarget ?? step.target ?? '';
      const onClick = (event: MouseEvent) => {
        if (!(event.target instanceof Element) || !event.target.closest(tourSelector(clickKey))) return;
        const nextId = nextStepId(tour.variant, step, ctx);
        if (!nextId) return;
        if (findStep(tour.variant, nextId)?.page === component) {
          // After the click has done its work (a drawer opening), not before.
          window.setTimeout(() => {
            highlighter().clear();
            setTour((current) => (current ? { ...current, stepId: nextId } : current));
          }, 0);
        } else {
          // Not state: the step stays on screen until the page changes. Written through for a click
          // that loads a whole new page, which this provider only sees again as its boot page.
          pendingStepRef.current = nextId;
          writeStoredTour(owner, { tour: { ...tour, pendingStepId: nextId }, watched: readStoredTour(owner).watched });
        }
      };
      document.addEventListener('click', onClick, true);
      removeClickListener = () => document.removeEventListener('click', onClick, true);
    };

    void present();
    return () => {
      cancelled = true;
      aborter.abort();
      removeClickListener?.();
      removeKeyListener?.();
      setModal(null);
      if (step.leaveEvent) window.dispatchEvent(new CustomEvent(step.leaveEvent));
    };
  }, [
    tour,
    owner,
    component,
    memberHasAgent,
    memberFirstProjectId,
    memberFeedbackEnabled,
    targetTimeoutMs,
    pollIntervalMs,
    highlighter,
    finish,
    advance,
    pauseTour,
    setTour,
    setWatched,
  ]);

  const openRunResult = useCallback(
    (run: WatchedRun) => {
      notifications.hide(`product-tour-run-${run.runId}`);
      router.visit(companyProjectWorkflowRunPath(run.projectId, run.runId), {
        onSuccess: () =>
          setTour({
            variant: 'a',
            stepId: RUN_RESULT_STEP,
            projectId: run.projectId,
            runId: run.runId,
            taskId: run.taskId ?? null,
            taskNumber: run.taskNumber ?? null,
          }),
      });
    },
    [setTour],
  );

  useEffect(() => {
    if (!watched) return;

    const timer = window.setInterval(async () => {
      if (Date.now() - watched.since > RUN_WATCH_LIMIT_MS) {
        setWatched(null);
        return;
      }
      const status = await fetchRunStatus(watched.projectId, watched.runId);
      if (!status?.finished) return;

      setWatched(null);
      if (tourOnScreenRef.current) return;
      notifications.show({
        id: `product-tour-run-${watched.runId}`,
        title: 'Your one-pager is ready',
        autoClose: false,
        message: (
          <Anchor component="button" type="button" size="sm" onClick={() => openRunResult(watched)}>
            See the result
          </Anchor>
        ),
      });
    }, pollIntervalMs);
    return () => window.clearInterval(timer);
  }, [watched, pollIntervalMs, openRunResult, setWatched]);

  const api = useMemo<ProductTourApi>(() => {
    const paused = tour?.pausedAt ? { variant: tour.variant, ...stepPosition(tour.variant, tour.stepId) } : null;
    return { active: tour !== null && !paused, paused, start, resume, dismiss };
  }, [tour, start, resume, dismiss]);

  const currentStep = tour && !tour.pausedAt ? findStep(tour.variant, tour.stepId) : undefined;
  const showRunIndicator =
    currentStep?.watchRun &&
    tour?.projectId &&
    tour.runId &&
    (currentStep.page === 'any' || currentStep.page === component);

  const leaveTo = (url: string | null, post = false) => {
    if (!modal) return;
    finish(modal.tour.variant);
    if (!url) return;
    if (post) router.post(url);
    else router.visit(url);
  };

  return (
    <ProductTourContext.Provider value={api}>
      {children}
      {showRunIndicator && tour?.projectId && tour.runId ? (
        <TourRunIndicator projectId={tour.projectId} runId={tour.runId} pollIntervalMs={pollIntervalMs} />
      ) : null}
      {modal && (
        <TourModal
          kind={modal.step.modal ?? 'welcome'}
          title={modal.step.title}
          body={stepBody(modal.step, modal.ctx)}
          progress={`${stepPosition(modal.tour.variant, modal.step.id).step} of ${stepPosition(modal.tour.variant, modal.step.id).total}`}
          onNext={() => advance(modal.step, modal.tour, modal.ctx)}
          onPause={() => pauseTour(modal.tour)}
          onFinish={() => leaveTo(null)}
          onTemplates={() => leaveTo(templatesPath())}
          onBuildWithAi={() => leaveTo(companyGettingStartedBuildWithAiPath(), true)}
          onPersonalMcp={() => leaveTo(mcpProfilePath())}
        />
      )}
    </ProductTourContext.Provider>
  );
}

const INACTIVE: ProductTourApi = { active: false, paused: null, start: () => {}, resume: () => {}, dismiss: () => {} };

/** The running tour, if any. Outside ProductTourProvider (a component test) nothing starts. */
export function useProductTour(): ProductTourApi {
  return useContext(ProductTourContext) ?? INACTIVE;
}
