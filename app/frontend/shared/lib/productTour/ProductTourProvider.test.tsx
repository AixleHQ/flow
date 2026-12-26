import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { answerFetch } from 'test/fetchStub';
import { act, renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import {
  companyProductTourPath,
  companyProjectBoardPath,
  companyProjectWorkflowRunPath,
  companyProjectsPath,
  latestCompanyProjectWorkflowRunsPath,
  profilePath,
  statusCompanyProjectWorkflowRunPath,
  templatesPath,
} from 'shared/routes';

import type { Highlight } from './highlighter';
import { ProductTourProvider, type TourPage, useProductTour } from './ProductTourProvider';
import { HELLO_FLOW_CARD, TOUR_EVENTS } from './tours';
import type { StoredTour, WatchedRun } from './tourStorage';

const highlighter = { show: vi.fn<(highlight: Highlight) => void>(), clear: vi.fn() };

const lastShown = () => highlighter.show.mock.lastCall?.[0];

const tourPage = (component: string, props: Record<string, unknown> = {}): TourPage => ({
  component,
  props: {
    currentUser: { configuredAgents: ['claude_code'] },
    projects: [{ id: 7 }],
    ...props,
  },
});

const navigate = (page: TourPage) => {
  const listener = vi
    .mocked(router.on)
    .mock.calls.filter(([name]) => name === 'navigate')
    .at(-1)?.[1] as unknown as (event: unknown) => void;
  act(() => listener({ detail: { page } }));
};

const storeTour = (tour: Partial<StoredTour>, watched: WatchedRun | null = null) =>
  localStorage.setItem(
    'product-tour',
    JSON.stringify({
      tour: { variant: 'a', stepId: 'a-welcome', projectId: null, runId: null, ...tour },
      watched,
    }),
  );

const stored = () => JSON.parse(localStorage.getItem('product-tour') ?? '{}') as { tour?: StoredTour };
const storedTour = () => stored().tour;

function Starter() {
  const { start, resume, dismiss, paused, active } = useProductTour();
  return (
    <>
      <button type="button" onClick={() => start('a')}>
        start tour
      </button>
      <button type="button" onClick={resume}>
        resume tour
      </button>
      <button type="button" onClick={() => dismiss('a')}>
        dismiss tour
      </button>
      <output aria-label="tour status">
        {paused ? `paused ${paused.variant} ${paused.step}/${paused.total}` : active ? 'running' : 'idle'}
      </output>
    </>
  );
}

/** Stand-ins for the page elements the steps point at. */
function Targets({ keys }: { keys: string[] }) {
  return (
    <>
      {keys.map((key) => (
        <button key={key} type="button" data-tour={key}>
          {key}
        </button>
      ))}
    </>
  );
}

const renderTour = (page: TourPage, targets: string[] = [], options: { targetTimeoutMs?: number } = {}) =>
  renderPage(
    <ProductTourProvider
      initialPage={page}
      highlighter={highlighter}
      targetTimeoutMs={options.targetTimeoutMs ?? 0}
      pollIntervalMs={5}
    >
      <Starter />
      <Targets keys={targets} />
    </ProductTourProvider>,
  );

const addCard = (parent: HTMLElement, attrs: Record<string, string> = {}) => {
  const card = document.createElement('div');
  card.dataset.tour = 'board-card';
  Object.assign(card.dataset, attrs);
  act(() => {
    parent.append(card);
  });
  return card;
};

const addTarget = (key: string) => {
  const target = document.createElement('button');
  target.type = 'button';
  target.dataset.tour = key;
  target.textContent = key;
  act(() => {
    document.body.append(target);
  });
  return target;
};

const listen = (event: string) => {
  const heard = vi.fn();
  window.addEventListener(event, heard);
  return heard;
};

describe('ProductTourProvider', () => {
  beforeEach(() => localStorage.clear());
  afterEach(() => {
    localStorage.clear();
    document.querySelectorAll('[data-tour="board-trigger-column"]').forEach((node) => node.remove());
  });

  it('opens tour A with a welcome on the projects page, then points at Templates', async () => {
    renderTour(tourPage('Projects/IndexPage'), ['nav-templates']);

    await userEvent.click(screen.getByRole('button', { name: 'start tour' }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
    expect(await screen.findByRole('dialog', { name: /Welcome to Flow/ })).toHaveTextContent('1 of 13');
    expect(highlighter.show).not.toHaveBeenCalled();

    await userEvent.click(screen.getByRole('button', { name: 'Show me' }));

    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Templates', interactive: true, side: 'right' }));
    expect(lastShown()?.primary).toBeUndefined();
    expect(lastShown()?.progress).toBe('2 of 13');
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('pauses the tour from the welcome’s Skip tour, without recording it as finished', async () => {
    const fetchSpy = answerFetch({});
    renderTour(tourPage('Projects/IndexPage'));
    await userEvent.click(screen.getByRole('button', { name: 'start tour' }));

    await userEvent.click(await screen.findByRole('button', { name: 'Skip tour' }));

    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 1/13');
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it('moves past a click step only when the click lands on the target and its page opens', async () => {
    storeTour({ stepId: 'a-templates' });
    renderTour(tourPage('Projects/IndexPage'), ['nav-templates', 'elsewhere', HELLO_FLOW_CARD]);
    await waitFor(() => expect(lastShown()?.title).toBe('Templates'));

    await userEvent.click(screen.getByRole('button', { name: 'elsewhere' }));
    navigate(tourPage('Templates/IndexPage'));
    expect(storedTour()?.stepId).toBe('a-templates');

    navigate(tourPage('Projects/IndexPage'));
    await waitFor(() => expect(highlighter.show).toHaveBeenCalledTimes(2));
    await userEvent.click(screen.getByRole('button', { name: 'nav-templates' }));
    navigate(tourPage('Templates/IndexPage'));

    await waitFor(() => expect(lastShown()?.title).toBe('Hello Flow'));
    expect(storedTour()?.stepId).toBe('a-hello-flow');
  });

  it('picks the tour up after a click that loads a whole new page', async () => {
    storeTour({ stepId: 'a-install-link' });
    const { unmount } = renderTour(tourPage('Templates/ShowPage'), ['template-install']);
    await waitFor(() => expect(lastShown()?.title).toBe('Install it'));

    await userEvent.click(screen.getByRole('button', { name: 'template-install' }));
    unmount();
    renderTour(tourPage('Templates/InstallPage'), ['install-submit']);

    await waitFor(() => expect(lastShown()?.title).toBe('A project of your own'));
    expect(storedTour()).toMatchObject({ stepId: 'a-install' });
  });

  it('moves on from a Next step with the right arrow key', async () => {
    storeTour({ stepId: 'a-inside' });
    renderTour(tourPage('Templates/ShowPage'), ['template-parts', 'template-install']);
    await waitFor(() => expect(lastShown()?.title).toBe('How the assistant works'));

    await userEvent.keyboard('{ArrowRight}');

    await waitFor(() => expect(lastShown()?.title).toBe('Install it'));
    expect(storedTour()).toMatchObject({ stepId: 'a-install-link' });
  });

  it('has the member switch the trigger on, then opens the board on Next', async () => {
    storeTour({ stepId: 'a-install' });
    renderTour(tourPage('Templates/InstallPage'), ['install-submit', 'setup-trigger-activate', 'setup-checklist']);
    await waitFor(() => expect(lastShown()?.title).toBe('A project of your own'));

    await userEvent.click(screen.getByRole('button', { name: 'install-submit' }));
    navigate(tourPage('Projects/TemplateInstalls/ShowPage', { project: { id: 42 } }));
    await waitFor(() => expect(lastShown()?.title).toBe('Switch the trigger on'));

    await userEvent.click(screen.getByRole('button', { name: 'setup-trigger-activate' }));
    await waitFor(() => expect(lastShown()?.title).toBe('Ready to go'));
    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(companyProjectBoardPath(42));
    expect(storedTour()).toMatchObject({ stepId: 'a-board', projectId: 42 });
  });

  it('opens the create drawer, offers to fill in a company, and moves on once the card is on the board', async () => {
    const fill = listen(TOUR_EVENTS.fillTaskTitle);
    storeTour({ stepId: 'a-board', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage'), ['board-add-task', 'create-task-form', 'board']);
    await waitFor(() => expect(lastShown()?.title).toBe('The board'));

    await userEvent.click(screen.getByRole('button', { name: 'board-add-task' }));
    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'A company name', interactive: true }));

    act(() =>
      lastShown()
        ?.actions.find((action) => action.label === 'Use dualbootpartners.com')
        ?.onClick(),
    );
    expect(fill.mock.lastCall?.[0]).toMatchObject({ detail: { title: 'dualbootpartners.com' } });

    addCard(document.body);
    await waitFor(() => expect(lastShown()?.title).toBe('Send it to work'));
    expect(lastShown()?.actions.map((action) => action.label)).toEqual(['Move to Researching']);
  });

  it('starts following the run once the card is in Researching, and opens the run page when it exists', async () => {
    let polls = 0;
    const fetchSpy = answerFetch({
      [`GET ${latestCompanyProjectWorkflowRunsPath(5)}`]: () => {
        polls += 1;
        return polls < 2 ? null : { id: 9, state: 'running', finished: false };
      },
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: { id: 9, state: 'running', finished: false },
    });
    const move = listen(TOUR_EVENTS.moveCardToTrigger);
    storeTour({ stepId: 'a-send', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage'), ['board']);
    await waitFor(() => expect(lastShown()?.title).toBe('Send it to work'));

    act(() => lastShown()?.actions[0]?.onClick());
    expect(move).toHaveBeenCalled();

    const column = document.createElement('div');
    column.dataset.tour = 'board-trigger-column';
    document.body.append(column);
    const card = addCard(column, { taskId: '3', taskNumber: '12' });

    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'The workflow is starting', element: card }));
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(companyProjectWorkflowRunPath(5, 9)));
    expect(fetchSpy.mock.calls.map(([url]) => String(url))).toContain(
      latestCompanyProjectWorkflowRunsPath(5, { task_id: 3 }),
    );
    expect(latestCompanyProjectWorkflowRunsPath(5, { task_id: 3 })).toMatch(/\?task_id=3$/);
    expect(stored()).toMatchObject({
      tour: { stepId: 'a-run', runId: 9, taskId: 3, taskNumber: 12 },
      watched: { projectId: 5, runId: 9, taskId: 3, taskNumber: 12 },
    });
  });

  it('points to agent setup instead of the board when no agent is connected', async () => {
    storeTour({ stepId: 'a-board', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage', { currentUser: { configuredAgents: [] } }), ['board-add-task']);

    await waitFor(() => expect(lastShown()?.title).toBe('Connect an agent to run'));
    expect(lastShown()?.primary?.label).toBe('Open profile');
  });

  it('keeps the run in sight in the corner while walking the sidebar', async () => {
    answerFetch({ [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: { id: 9, state: 'running', finished: false } });
    const expand = listen('product-tour:expand-sidebar');
    storeTour({ stepId: 'a-nav-triggers', projectId: 5, runId: 9 });

    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['nav-triggers']);

    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Triggers', progress: '9 of 13' }));
    expect(lastShown()?.description).toMatch(/on a schedule/);
    expect(expand).toHaveBeenCalled();
    expect(await screen.findByText('The agents are working on your card')).toBeInTheDocument();
  });

  it('shows in the corner that the run is paused on a refused login, with a way to sign in again', async () => {
    answerFetch({
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: {
        id: 9,
        state: 'paused',
        finished: false,
        auth_pause: { agent_type: 'claude_code' },
      },
    });
    storeTour({ stepId: 'a-nav-triggers', projectId: 5, runId: 9 });

    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['nav-triggers']);

    expect(await screen.findByText('Paused: your Claude Code login was refused')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Sign in again' })).toHaveAttribute(
      'href',
      profilePath({ authenticate: 'claude_code' }),
    );
    expect(screen.queryByText('The agents are working on your card')).not.toBeInTheDocument();
  });

  it('waits for the run to end, then opens the board with the finished card', async () => {
    let polls = 0;
    answerFetch({
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: () => {
        polls += 1;
        return { id: 9, state: polls < 3 ? 'running' : 'completed', finished: polls >= 3 };
      },
    });
    storeTour({ stepId: 'a-wait', projectId: 5, runId: 9, taskId: 3, taskNumber: 12 });
    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['run-sessions']);

    await waitFor(() => expect(lastShown()?.primary?.label).toBe('Open it'));
    const waiting = highlighter.show.mock.calls
      .map(([shown]) => shown)
      .find((shown) => /still at work/.test(shown.description));
    expect(waiting?.primary).toBeUndefined();
    expect(lastShown()?.description).toBe('Your one-pager is ready.');

    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(companyProjectBoardPath(5));
    expect(storedTour()?.stepId).toBe('a-done-card');
  });

  it('says the run is paused on a refused login, offers to sign in again, and waits on once it resumes', async () => {
    let paused = true;
    answerFetch({
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: () => {
        return {
          id: 9,
          state: paused ? 'paused' : 'running',
          finished: false,
          auth_pause: paused ? { agent_type: 'claude_code' } : null,
        };
      },
    });
    storeTour({ stepId: 'a-wait', projectId: 5, runId: 9, taskId: 3, taskNumber: 12 });
    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['run-sessions']);

    await waitFor(() => expect(lastShown()?.description).toMatch(/paused: your Claude Code login was refused/));
    act(() => lastShown()?.primary?.onClick());
    expect(router.visit).toHaveBeenCalledWith(profilePath({ authenticate: 'claude_code' }));

    paused = false;
    await waitFor(() => expect(lastShown()?.description).toMatch(/still at work/));
    expect(lastShown()?.primary).toBeUndefined();
  });

  it('points at the finished card, then opens it', async () => {
    storeTour({ stepId: 'a-done-card', projectId: 5, runId: 9, taskId: 3, taskNumber: 12 });
    const card = addCard(document.body, { taskId: '3' });
    renderTour(tourPage('Projects/Board/BoardPage'));

    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Done by itself', element: card }));
    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(`${companyProjectBoardPath(5)}?n=12`);
    expect(storedTour()?.stepId).toBe('a-assets-tab');
    card.remove();
  });

  it('skips the result after a failed run and goes on to the menu', async () => {
    answerFetch({ [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: { id: 9, state: 'failed', finished: true } });
    storeTour({ stepId: 'a-wait', projectId: 5, runId: 9 });
    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['run-sessions']);

    await waitFor(() => expect(lastShown()?.description).toMatch(/The card’s comment says why/));
    act(() => lastShown()?.primary?.onClick());

    expect(storedTour()?.stepId).toBe('a-menu');
  });

  it('closes the preview when the member moves on from it', async () => {
    const close = listen(TOUR_EVENTS.closeAssetPreview);
    storeTour({ stepId: 'a-preview', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage'), ['asset-preview']);
    await waitFor(() => expect(lastShown()?.title).toBe('Here it is'));

    act(() => lastShown()?.primary?.onClick());

    await waitFor(() => expect(close).toHaveBeenCalled());
    expect(storedTour()?.stepId).toBe('a-menu');
  });

  it('opens the user menu for its step, leaves out feedback where it is off, and closes the menu after', async () => {
    const open = listen(TOUR_EVENTS.openUserMenu);
    const close = listen(TOUR_EVENTS.closeUserMenu);
    storeTour({ stepId: 'a-menu' });
    renderTour(tourPage('Projects/Board/BoardPage', { settings: { feedbackEnabled: false } }), ['user-menu']);

    await waitFor(() => expect(lastShown()?.title).toBe('Your menu'));
    expect(open).toHaveBeenCalled();
    expect(lastShown()?.description).not.toMatch(/feedback/);

    act(() => lastShown()?.primary?.onClick());

    await waitFor(() => expect(close).toHaveBeenCalled());
    expect(await screen.findByRole('dialog', { name: /That was the whole loop/ })).toBeInTheDocument();
  });

  it('ends with the recap, whose next steps finish the tour', async () => {
    const fetchSpy = answerFetch({ [`PATCH ${companyProductTourPath()}`]: new Response(null, { status: 204 }) });
    storeTour({ stepId: 'a-recap' });
    renderTour(tourPage('Projects/Board/BoardPage'));

    const recap = await screen.findByRole('dialog', { name: /That was the whole loop/ });
    expect(recap).toHaveTextContent('13 of 13');
    expect(screen.getByRole('link', { name: 'Read the docs' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Install another template' }));

    expect(router.visit).toHaveBeenCalledWith(templatesPath());
    expect(storedTour()).toBeUndefined();
    expect(fetchSpy).toHaveBeenCalledWith(
      companyProductTourPath(),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ variant: 'a' }) }),
    );
  });

  it('resumes from the stored step after a reload', async () => {
    storeTour({ stepId: 'a-inside' });

    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);

    await waitFor(() => expect(lastShown()?.title).toBe('How the assistant works'));
    expect(lastShown()?.progress).toBe('3 of 13');
  });

  it('offers to skip the step when a target never appears, rather than hanging', async () => {
    storeTour({ stepId: 'a-inside' });

    renderTour(tourPage('Templates/ShowPage'));

    await waitFor(() => expect(lastShown()?.title).toBe('How the assistant works'));
    expect(lastShown()?.element).toBeUndefined();
    expect(lastShown()?.actions.map((action) => action.label)).toEqual(['Skip this step']);
  });

  it('highlights a target that shows up after the step gave up on it', async () => {
    storeTour({ stepId: 'a-inside' });
    renderTour(tourPage('Templates/ShowPage'));
    await waitFor(() => expect(lastShown()?.actions.map((action) => action.label)).toEqual(['Skip this step']));

    const target = addTarget('template-parts');

    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'How the assistant works', element: target }));
    expect(lastShown()?.primary?.label).toBe('Next');
    target.remove();
  });

  it('waits for the Assets tab of the reloaded board, then follows the click on it to the picture', async () => {
    const openAssets = listen(TOUR_EVENTS.openAssetsTab);
    storeTour({ stepId: 'a-assets-tab', projectId: 5, taskId: 3, taskNumber: 12 });
    renderTour(tourPage('Projects/Board/BoardPage'));
    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Your one-pager', description: 'One moment…' }));
    expect(lastShown()?.actions).toEqual([]);

    const tab = addTarget('task-assets-tab');

    await waitFor(() => expect(lastShown()).toMatchObject({ element: tab, interactive: true }));
    await userEvent.click(screen.getByRole('button', { name: 'task-assets-tab' }));

    await waitFor(() => expect(storedTour()?.stepId).toBe('a-picture'));
    await waitFor(() => expect(openAssets).toHaveBeenCalled());
    tab.remove();
  });

  it('stops watching for a missing target once the member has paused the tour', async () => {
    storeTour({ stepId: 'a-inside' });
    renderTour(tourPage('Templates/ShowPage'));
    await waitFor(() => expect(lastShown()?.actions.map((action) => action.label)).toEqual(['Skip this step']));

    act(() => lastShown()?.onClose?.());
    const shownBefore = highlighter.show.mock.calls.length;
    const target = addTarget('template-parts');

    await new Promise((resolve) => window.setTimeout(resolve, 20));
    expect(highlighter.show).toHaveBeenCalledTimes(shownBefore);
    target.remove();
  });

  it('pauses the tour on close and goes back to the paused page on resume', async () => {
    window.history.replaceState(null, '', '/templates/aixle/hello-flow?tab=parts');
    storeTour({ stepId: 'a-inside' });
    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);
    await waitFor(() => expect(lastShown()?.title).toBe('How the assistant works'));

    act(() => lastShown()?.onClose?.());

    expect(storedTour()).toMatchObject({ stepId: 'a-inside', pausedAt: '/templates/aixle/hello-flow?tab=parts' });
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 3/13');
    expect(screen.getByText('Tour paused')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'resume tour' }));

    expect(router.visit).toHaveBeenCalledWith('/templates/aixle/hello-flow?tab=parts', expect.anything());
    act(() => vi.mocked(router.visit).mock.lastCall?.[1]?.onFinish?.(undefined as never));
    expect(storedTour()?.pausedAt).toBeNull();
  });

  it('resumes on the reloaded page, not on the target the reload is about to replace', async () => {
    storeTour({ stepId: 'a-inside', pausedAt: '/templates/aixle/hello-flow' });
    renderTour(tourPage('Templates/ShowPage'));
    const replaced = addTarget('template-parts');

    await userEvent.click(screen.getByRole('button', { name: 'resume tour' }));
    replaced.remove();
    const target = addTarget('template-parts');
    act(() => vi.mocked(router.visit).mock.lastCall?.[1]?.onFinish?.(undefined as never));

    await waitFor(() => expect(lastShown()?.element).toBe(target));
    target.remove();
  });

  it('records the tour as finished when the member dismisses it', async () => {
    const fetchSpy = answerFetch({ [`PATCH ${companyProductTourPath()}`]: new Response(null, { status: 204 }) });
    storeTour({ stepId: 'a-inside', pausedAt: '/templates/aixle/hello-flow' });
    renderTour(tourPage('GettingStarted/GettingStartedPage'));

    await userEvent.click(screen.getByRole('button', { name: 'dismiss tour' }));

    expect(storedTour()).toBeUndefined();
    expect(fetchSpy).toHaveBeenCalledWith(companyProductTourPath(), expect.objectContaining({ method: 'PATCH' }));
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(companyProjectsPath()));
  });

  it('keeps each member’s tour apart on a shared browser', () => {
    const owner = (userId: number) => ({
      currentUser: { id: userId, currentCompany: { id: 3 }, configuredAgents: [] },
    });
    localStorage.setItem(
      'product-tour:1:3',
      JSON.stringify({
        tour: { variant: 'a', stepId: 'a-inside', projectId: null, runId: null, pausedAt: '/x' },
        watched: null,
      }),
    );

    renderTour(tourPage('Projects/IndexPage', owner(2)));
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('idle');

    navigate(tourPage('Projects/IndexPage', owner(1)));
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 3/13');
  });

  it('tells a member who paused the tour when their run has finished, and takes them back to it', async () => {
    answerFetch({
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: { id: 9, state: 'completed', finished: true },
    });
    storeTour(
      { stepId: 'a-nav-tasks', projectId: 5, runId: 9, pausedAt: '/x' },
      { projectId: 5, runId: 9, taskId: 3, taskNumber: 12, since: Date.now() },
    );
    renderTour(tourPage('Projects/IndexPage'));

    await userEvent.click(await screen.findByRole('button', { name: 'See the result' }));
    expect(screen.getByText('Your one-pager is ready')).toBeInTheDocument();

    const [url, options] = vi.mocked(router.visit).mock.lastCall ?? [];
    expect(url).toBe(companyProjectWorkflowRunPath(5, 9));
    act(() => options?.onSuccess?.(undefined as never));

    expect(storedTour()).toMatchObject({ stepId: 'a-wait', runId: 9, taskId: 3, taskNumber: 12 });
  });

  it('stays quiet about the finished run while the tour itself is on screen', async () => {
    const status = vi.fn(() => ({ id: 9, state: 'completed', finished: true }));
    answerFetch({ [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: status });
    storeTour({ stepId: 'a-inside', projectId: 5, runId: 9 }, { projectId: 5, runId: 9, since: Date.now() });
    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);

    await waitFor(() => expect(status).toHaveBeenCalled());
    await waitFor(() => expect(JSON.parse(localStorage.getItem('product-tour') ?? '{}').watched).toBeNull());
    expect(screen.queryByText('See the result')).not.toBeInTheDocument();
  });

  it('runs tour B from the projects to the first project board', async () => {
    storeTour({ variant: 'b', stepId: 'b1' });
    renderTour(tourPage('Projects/IndexPage'), ['projects-list']);
    await waitFor(() => expect(lastShown()?.title).toBe('Projects'));

    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(companyProjectBoardPath(7));
    expect(storedTour()?.stepId).toBe('b2');
  });

  it('goes straight to the closing words when a viewer sees no project', async () => {
    storeTour({ variant: 'b', stepId: 'b1' });
    renderTour(tourPage('Projects/IndexPage', { projects: [] }));
    await waitFor(() => expect(lastShown()?.title).toBe('Projects'));

    act(() =>
      lastShown()
        ?.actions.find((action) => action.label === 'Skip this step')
        ?.onClick(),
    );

    await waitFor(() => expect(lastShown()?.description).toMatch(/Ask an admin to give you edit access/));
  });
});
