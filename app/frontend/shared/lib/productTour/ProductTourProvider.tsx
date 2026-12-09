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
  companyGettingStartedPath,
  companyProductTourPath,
  companyProjectWorkflowRunPath,
  companyProjectsPath,
  profilePath,
  statusCompanyProjectWorkflowRunPath,
} from 'shared/routes';

import { createDriverHighlighter, type Highlight, type TourHighlighter } from './highlighter';
import { EXPAND_SIDEBAR_EVENT } from './sidebarEvent';
import {
  findStep,
  firstStepId,
  nextStepId,
  RUN_RESULT_STEP,
  stepBody,
  stepPosition,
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

interface RunStatus {
  state: string;
  finished: boolean;
}

const RUN_PAGE = 'Projects/WorkflowRuns/ShowPage';
const BOARD_PAGE = 'Projects/Board/BoardPage';
// The pages the tour takes its project and run from: the install it just made, the card whose run it
// follows, the run itself.
const CAPTURE_PAGES = ['Projects/TemplateInstalls/ShowPage', BOARD_PAGE, RUN_PAGE];
const RUN_WATCH_LIMIT_MS = 15 * 60 * 1000;
// An `appear` step waits for the member, however long they take.
const APPEAR_WAIT_MS = 24 * 60 * 60 * 1000;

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

const tourEnabled = (page: TourPage | null) =>
  Boolean((page?.props.features as { productTour?: boolean } | undefined)?.productTour);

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
  const runId = capturedRunId(page) ?? tour.runId;
  return projectId === tour.projectId && runId === tour.runId ? tour : { ...tour, projectId, runId };
}

function capturedRunId(page: TourPage): number | null {
  if (page.component === RUN_PAGE) return idOf(page.props.run);
  if (page.component === BOARD_PAGE) {
    const runs = page.props.taskWorkflowRuns;
    return Array.isArray(runs) ? idOf(runs[0]) : null;
  }
  return null;
}

const targetSelectorOf = (step: TourStep) => step.targetSelector ?? (step.target ? tourSelector(step.target) : null);

async function fetchRunStatus(projectId: number, runId: number): Promise<RunStatus | null> {
  try {
    const response = await apiFetch(statusCompanyProjectWorkflowRunPath(projectId, runId));
    return response.ok ? ((await response.json()) as RunStatus) : null;
  } catch {
    return null;
  }
}

async function recordFinished(variant: TourVariant): Promise<void> {
  // A failed write only means Getting started shows up once more after the next sign-in.
  await apiFetch(companyProductTourPath(), {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ variant }),
  }).catch(() => {});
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

  const pause = useCallback(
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
    setTour({ ...tour, pausedAt: null });
    router.visit(url);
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
      if (step.needsRunStatus && !ctx.runFinished && current.projectId && current.runId) {
        setWatched({ projectId: current.projectId, runId: current.runId, since: Date.now() });
      }
      const url = step.visitOnNext?.(ctx) ?? null;
      highlighter().clear();
      setTour({ ...current, stepId: nextId });
      if (url) router.visit(url);
    },
    [finish, highlighter, setTour, setWatched],
  );

  const enabled = tourEnabled(page);
  const memberHasAgent = hasAgent(page);
  const memberFirstProjectId = firstProjectId(page);
  const component = page?.component ?? null;

  useEffect(() => {
    if (!tour || !component) return;
    if (!enabled || tour.pausedAt) {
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
    const { step: number, total } = stepPosition(tour.variant, step.id);
    const show = (highlight: Omit<Highlight, 'actions' | 'progress' | 'onClose'>, actions: Highlight['actions'] = []) =>
      highlighter().show({ ...highlight, actions, progress: `${number} of ${total}`, onClose: () => pause(tour) });

    const present = async () => {
      let ctx: TourContext = {
        projectId: tour.projectId,
        runId: tour.runId,
        runState: null,
        runFinished: false,
        hasAgent: memberHasAgent,
        firstProjectId: memberFirstProjectId,
      };
      if (step.needsRunStatus && tour.projectId && tour.runId) {
        const status = await fetchRunStatus(tour.projectId, tour.runId);
        if (cancelled) return;
        ctx = { ...ctx, runState: status?.state ?? null, runFinished: status?.finished ?? false };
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
      const selector = targetSelectorOf(step);
      if (selector && step.targetWaitMs && !document.querySelector(selector)) {
        show({ title: step.title, description: 'One moment…', interactive: false });
      }
      const element = selector
        ? await waitForSelector(selector, step.targetWaitMs ?? targetTimeoutMs, aborter.signal)
        : null;
      if (cancelled) return;

      if (selector && !element) {
        const nextId = nextStepId(tour.variant, step, ctx);
        const nextPage = nextId ? findStep(tour.variant, nextId)?.page : null;
        // Skipping only helps when the next step can be reached from here without the click.
        const canSkip = step.advance !== 'click' || nextPage === 'any' || nextPage === component;
        show(
          { title: step.title, description: stepBody(step, ctx), interactive: false },
          canSkip ? [{ label: 'Skip this step', onClick: () => advance(step, tour, ctx) }] : [],
        );
        return;
      }

      if (element instanceof HTMLElement && step.openTarget?.(ctx)) element.click();

      const base = {
        element: element ?? undefined,
        title: step.title,
        description: stepBody(step, ctx),
        side: step.popoverSide,
      };
      if (step.advance === 'appear') {
        show({ ...base, interactive: true });
        const appeared = await waitForSelector(step.appears ?? '', APPEAR_WAIT_MS, aborter.signal);
        if (!cancelled && appeared) advance(step, tour, ctx);
        return;
      }
      if (step.advance !== 'click') {
        const last = step.advance === 'finish';
        show({
          ...base,
          interactive: false,
          primary: {
            label: last ? 'Finish' : 'Next',
            onClick: () => (last ? finish(tour.variant) : advance(step, tour, ctx)),
          },
        });
        return;
      }

      show({ ...base, interactive: true });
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
    };
  }, [
    tour,
    owner,
    component,
    enabled,
    memberHasAgent,
    memberFirstProjectId,
    targetTimeoutMs,
    highlighter,
    finish,
    advance,
    pause,
    setTour,
  ]);

  const openRunResult = useCallback(
    (run: WatchedRun) => {
      notifications.hide(`product-tour-run-${run.runId}`);
      // The toast usually fires on this very run page. Starting the step before the visit lands lets it
      // open the Assets tab on the page that the visit then remounts back to Sessions.
      router.visit(companyProjectWorkflowRunPath(run.projectId, run.runId), {
        onSuccess: () => setTour({ variant: 'a', stepId: RUN_RESULT_STEP, projectId: run.projectId, runId: run.runId }),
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
      notifications.show({
        id: `product-tour-run-${watched.runId}`,
        title: 'Your first run finished',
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

  return <ProductTourContext.Provider value={api}>{children}</ProductTourContext.Provider>;
}

const INACTIVE: ProductTourApi = { active: false, paused: null, start: () => {}, resume: () => {}, dismiss: () => {} };

/** The running tour, if any. Outside ProductTourProvider (a component test) nothing starts. */
export function useProductTour(): ProductTourApi {
  return useContext(ProductTourContext) ?? INACTIVE;
}
