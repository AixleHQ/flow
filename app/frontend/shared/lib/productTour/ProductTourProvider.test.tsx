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
  statusCompanyProjectWorkflowRunPath,
} from 'shared/routes';

import type { Highlight } from './highlighter';
import { ProductTourProvider, type TourPage, useProductTour } from './ProductTourProvider';
import { HELLO_FLOW_CARD } from './tours';
import type { StoredTour } from './tourStorage';

const highlighter = { show: vi.fn<(highlight: Highlight) => void>(), clear: vi.fn() };

const lastShown = () => highlighter.show.mock.lastCall?.[0];

const tourPage = (component: string, props: Record<string, unknown> = {}): TourPage => ({
  component,
  props: {
    features: { productTour: true },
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

const storeTour = (tour: Partial<StoredTour>) =>
  localStorage.setItem(
    'product-tour',
    JSON.stringify({
      tour: { variant: 'a', stepId: 'a1', projectId: null, runId: null, ...tour },
      watched: null,
    }),
  );

const storedTour = () => JSON.parse(localStorage.getItem('product-tour') ?? '{}').tour as StoredTour | undefined;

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

describe('ProductTourProvider', () => {
  beforeEach(() => localStorage.clear());
  afterEach(() => localStorage.clear());

  it('starts tour A on the projects page and points at Templates in the sidebar', async () => {
    renderTour(tourPage('Projects/IndexPage'), ['nav-templates']);

    await userEvent.click(screen.getByRole('button', { name: 'start tour' }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Templates', interactive: true }));
    expect(lastShown()?.primary).toBeUndefined();
    expect(lastShown()?.actions).toEqual([]);
    expect(lastShown()?.progress).toBe('1 of 18');
    expect(lastShown()?.onClose).toBeInstanceOf(Function);
  });

  it('moves past a click step only when the click lands on the target and its page opens', async () => {
    storeTour({ stepId: 'a1' });
    renderTour(tourPage('Projects/IndexPage'), ['nav-templates', 'elsewhere', HELLO_FLOW_CARD]);
    await waitFor(() => expect(lastShown()?.title).toBe('Templates'));

    await userEvent.click(screen.getByRole('button', { name: 'elsewhere' }));
    navigate(tourPage('Templates/IndexPage'));
    expect(storedTour()?.stepId).toBe('a1');

    navigate(tourPage('Projects/IndexPage'));
    await waitFor(() => expect(highlighter.show).toHaveBeenCalledTimes(2));
    await userEvent.click(screen.getByRole('button', { name: 'nav-templates' }));
    navigate(tourPage('Templates/IndexPage'));

    await waitFor(() => expect(lastShown()?.title).toBe('Hello Flow'));
    expect(storedTour()?.stepId).toBe('a2');
  });

  it('follows a click that stays on the page, such as Add task opening its drawer', async () => {
    storeTour({ stepId: 'a10', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage'), ['board-add-task', 'create-task-form']);
    await waitFor(() => expect(lastShown()?.title).toBe('Add a task'));

    await userEvent.click(screen.getByRole('button', { name: 'board-add-task' }));

    await waitFor(() => expect(lastShown()?.title).toBe('Name it after a company'));
    expect(lastShown()?.side).toBe('left');
  });

  it('moves on once the card the member created is on the board, and again once it is in Researching', async () => {
    storeTour({ stepId: 'a11', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage'), ['create-task-form', 'board']);
    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Name it after a company', interactive: true }));

    const card = document.createElement('div');
    card.dataset.tour = 'board-card';
    act(() => {
      document.body.append(card);
    });
    await waitFor(() => expect(lastShown()).toMatchObject({ title: 'Drag it to Researching', interactive: true }));

    const column = document.createElement('div');
    column.dataset.tour = 'board-trigger-column';
    act(() => {
      column.append(card);
      document.body.append(column);
    });
    await waitFor(() => expect(lastShown()?.title).toBe('A run started'));
    expect(lastShown()?.element).toBe(card);
    column.remove();
  });

  it('takes the run from the opened card and opens its page on Next', async () => {
    storeTour({ stepId: 'a14', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage', { project: { id: 5 }, taskWorkflowRuns: [{ id: 9 }] }), [
      'task-latest-run',
    ]);
    await waitFor(() => expect(lastShown()?.title).toBe('The card’s run'));

    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(companyProjectWorkflowRunPath(5, 9));
    expect(storedTour()).toMatchObject({ stepId: 'a15', runId: 9 });
  });

  it('points to agent setup instead of the board when no agent is connected', async () => {
    storeTour({ stepId: 'a10', projectId: 5 });
    renderTour(tourPage('Projects/Board/BoardPage', { currentUser: { configuredAgents: [] } }), ['board-add-task']);

    await waitFor(() => expect(lastShown()?.title).toBe('Connect an agent to run'));
    expect(lastShown()?.primary?.label).toBe('Open profile');
  });

  it('picks the tour up after a click that loads a whole new page', async () => {
    storeTour({ stepId: 'a4' });
    const { unmount } = renderTour(tourPage('Templates/ShowPage'), ['template-install']);
    await waitFor(() => expect(lastShown()?.title).toBe('Install it'));

    await userEvent.click(screen.getByRole('button', { name: 'template-install' }));
    unmount();
    renderTour(tourPage('Templates/InstallPage'), ['install-form', 'install-submit']);

    await waitFor(() => expect(lastShown()?.title).toBe('A new project'));
    expect(storedTour()).toMatchObject({ stepId: 'a5' });
  });

  it('has the member switch the trigger on, then visits the installed project on Next', async () => {
    storeTour({ stepId: 'a5' });
    renderTour(tourPage('Templates/InstallPage'), [
      'install-form',
      'install-submit',
      'setup-trigger-activate',
      'setup-checklist',
    ]);
    await waitFor(() => expect(lastShown()?.title).toBe('A new project'));

    await userEvent.click(screen.getByRole('button', { name: 'install-submit' }));
    navigate(tourPage('Projects/TemplateInstalls/ShowPage', { project: { id: 42 } }));
    await waitFor(() => expect(lastShown()?.title).toBe('Switch the trigger on'));

    await userEvent.click(screen.getByRole('button', { name: 'setup-trigger-activate' }));
    await waitFor(() => expect(lastShown()?.title).toBe('Ready to go'));
    act(() => lastShown()?.primary?.onClick());

    expect(router.visit).toHaveBeenCalledWith(expect.stringMatching(/\/projects\/42\/overview$/));
    expect(storedTour()).toMatchObject({ stepId: 'a8', projectId: 42 });
  });

  it('resumes from the stored step after a reload', async () => {
    storeTour({ stepId: 'a3' });

    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);

    await waitFor(() => expect(lastShown()?.title).toBe('What a project is made of'));
  });

  it('offers to skip the step when a target never appears, rather than hanging', async () => {
    storeTour({ stepId: 'a9', projectId: 5 });

    renderTour(tourPage('Projects/Workflows/WorkflowsPage'));

    await waitFor(() => expect(lastShown()?.title).toBe('Workflows'));
    expect(lastShown()?.element).toBeUndefined();
    expect(lastShown()?.actions.map((action) => action.label)).toEqual(['Skip this step']);
  });

  it('pauses the tour on close without recording it as finished', async () => {
    const fetchSpy = answerFetch({});
    window.history.replaceState(null, '', '/templates/aixle/hello-flow?tab=parts');
    storeTour({ stepId: 'a3' });
    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);
    await waitFor(() => expect(lastShown()?.title).toBe('What a project is made of'));

    act(() => lastShown()?.onClose?.());

    expect(highlighter.clear).toHaveBeenCalled();
    expect(storedTour()).toMatchObject({ stepId: 'a3', pausedAt: '/templates/aixle/hello-flow?tab=parts' });
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 3/18');
    expect(screen.getByText('Tour paused')).toBeInTheDocument();
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it('shows nothing while paused and goes back to the paused page on resume', async () => {
    storeTour({ stepId: 'a3', pausedAt: '/templates/aixle/hello-flow' });
    renderTour(tourPage('Templates/ShowPage'), ['template-parts']);
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 3/18');
    expect(highlighter.show).not.toHaveBeenCalled();

    await userEvent.click(screen.getByRole('button', { name: 'resume tour' }));

    expect(router.visit).toHaveBeenCalledWith('/templates/aixle/hello-flow');
    expect(storedTour()?.pausedAt).toBeNull();
    await waitFor(() => expect(lastShown()?.title).toBe('What a project is made of'));
  });

  it('records the tour as finished when the member dismisses it', async () => {
    const fetchSpy = answerFetch({ [`PATCH ${companyProductTourPath()}`]: new Response(null, { status: 204 }) });
    storeTour({ stepId: 'a3', pausedAt: '/templates/aixle/hello-flow' });
    renderTour(tourPage('GettingStarted/GettingStartedPage'));

    await userEvent.click(screen.getByRole('button', { name: 'dismiss tour' }));

    expect(storedTour()).toBeUndefined();
    expect(fetchSpy).toHaveBeenCalledWith(
      companyProductTourPath(),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ variant: 'a' }) }),
    );
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(companyProjectsPath()));
  });

  it('keeps each member’s tour apart on a shared browser', () => {
    const owner = (userId: number) => ({
      currentUser: { id: userId, currentCompany: { id: 3 }, configuredAgents: [] },
    });
    localStorage.setItem(
      'product-tour:1:3',
      JSON.stringify({
        tour: { variant: 'a', stepId: 'a3', projectId: null, runId: null, pausedAt: '/x' },
        watched: null,
      }),
    );

    renderTour(tourPage('Projects/IndexPage', owner(2)));
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('idle');

    navigate(tourPage('Projects/IndexPage', owner(1)));
    expect(screen.getByRole('status', { name: 'tour status' })).toHaveTextContent('paused a 3/18');
  });

  it('ends the tour while the run goes on and tells the member when it has finished', async () => {
    let polls = 0;
    answerFetch({
      [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: () => {
        polls += 1;
        return { id: 9, state: polls < 3 ? 'running' : 'completed', finished: polls >= 3 };
      },
    });
    storeTour({ stepId: 'a17', projectId: 5, runId: 9 });
    renderTour(tourPage('Projects/WorkflowRuns/ShowPage', { project: { id: 5 }, run: { id: 9 } }), ['run-assets-tab']);

    await waitFor(() => expect(lastShown()?.description).toMatch(/It takes about 3 minutes/));
    act(() => lastShown()?.primary?.onClick());
    expect(storedTour()?.stepId).toBe('a18');

    const seeResult = await screen.findByRole('button', { name: 'See the result' });
    expect(screen.getByText('Your first run finished')).toBeInTheDocument();
    await userEvent.click(seeResult);

    const [url, options] = vi.mocked(router.visit).mock.lastCall ?? [];
    expect(url).toBe(companyProjectWorkflowRunPath(5, 9));
    expect(storedTour()?.stepId).toBe('a18');

    const assetsTab = screen.getByRole('button', { name: 'run-assets-tab' });
    const opened = vi.fn();
    assetsTab.addEventListener('click', opened);
    act(() => options?.onSuccess?.(undefined as never));

    expect(storedTour()).toMatchObject({ stepId: 'a17', runId: 9 });
    await waitFor(() => expect(lastShown()?.description).toMatch(/Here is the result/));
    expect(opened).toHaveBeenCalled();
  });

  it('sends the member to the card after a failed run', async () => {
    answerFetch({ [`GET ${statusCompanyProjectWorkflowRunPath(5, 9)}`]: { id: 9, state: 'failed', finished: true } });
    storeTour({ stepId: 'a17', projectId: 5, runId: 9 });
    renderTour(tourPage('Projects/WorkflowRuns/ShowPage'), ['run-assets-tab']);

    await waitFor(() => expect(lastShown()?.description).toMatch(/The card’s comment says why/));
    act(() => lastShown()?.primary?.onClick());

    expect(storedTour()?.stepId).toBe('a18');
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

  it('shows nothing while the product tour flag is off', async () => {
    storeTour({ stepId: 'a3' });

    renderTour({ component: 'Templates/ShowPage', props: { features: { productTour: false } } }, ['template-parts']);

    await waitFor(() => expect(highlighter.clear).toHaveBeenCalled());
    expect(highlighter.show).not.toHaveBeenCalled();
  });
});
