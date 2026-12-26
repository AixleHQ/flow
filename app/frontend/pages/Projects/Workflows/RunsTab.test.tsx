import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderAuthedPage, screen, userEvent, waitFor } from 'test/renderPage';

import type { ListEntry } from '../Sessions/listEntry';

import { RunsTab } from './RunsTab';

type CableHandlers = { received: (data: Record<string, unknown>) => void };
let cable: CableHandlers | null = null;
vi.mock('shared/lib/actionCableConsumer', () => ({
  getConsumer: () => ({
    subscriptions: {
      create: (_params: unknown, handlers: CableHandlers) => {
        cable = handlers;
        return { unsubscribe: vi.fn() };
      },
    },
  }),
}));

const RUNS_ROUTE = 'GET /api/v1/projects/7/workflows/3/runs';

function buildRun(overrides: Partial<ListEntry> = {}): ListEntry {
  return {
    id: 41,
    kind: 'run',
    name: 'Release pipeline',
    state: 'completed',
    agentType: 'claude_code',
    mode: 'non_interactive',
    totalTokens: 1000,
    costCents: 10,
    startedAt: '2026-06-23T10:00:00Z',
    executionStartedAt: '2026-06-23T10:00:00Z',
    completedAt: '2026-06-23T10:11:00Z',
    createdAt: '2026-06-23T09:59:00Z',
    userName: 'Robin Doe',
    stepsCompleted: 1,
    stepsTotal: 1,
    failedSkippedSteps: [],
    sessions: [],
    ...overrides,
  } as ListEntry;
}

const page = (entries: ListEntry[], total = entries.length, next_page: number | null = null) => ({
  entries,
  total,
  next_page,
});

const renderTab = (props: Partial<Parameters<typeof RunsTab>[0]> = {}) =>
  renderAuthedPage(<RunsTab projectId={7} workflowId={3} isDraft={false} {...props} />);

const lastQuery = (spy: ReturnType<typeof answerFetch>) =>
  new URL(String(spy.mock.calls.at(-1)?.[0]), 'http://localhost').searchParams;

describe('Projects/Workflows/RunsTab', () => {
  it("lists the workflow's runs, each linking to its page, and links to the full list", async () => {
    answerFetch({ [RUNS_ROUTE]: page([buildRun()]) });
    renderTab();

    expect(await screen.findByRole('link', { name: 'Open run #41' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/41',
    );
    expect(screen.getByText('1 run')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open in Sessions & Runs' })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions?type=run&workflow_id=3',
    );
  });

  it('adds the next page under the first', async () => {
    const answers = [page([buildRun()], 2, 2), page([buildRun({ id: 40 })], 2)];
    const spy = answerFetch({ [RUNS_ROUTE]: () => answers.shift() });
    renderTab();

    await userEvent.click(await screen.findByRole('button', { name: 'Load more' }));

    expect(await screen.findByRole('link', { name: 'Open run #40' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open run #41' })).toBeInTheDocument();
    expect(lastQuery(spy).get('page')).toBe('2');
    expect(screen.queryByRole('button', { name: 'Load more' })).not.toBeInTheDocument();
  });

  it('asks for one status and says when no run has it', async () => {
    const answers = [page([buildRun()]), page([])];
    const spy = answerFetch({ [RUNS_ROUTE]: () => answers.shift() });
    renderTab();
    await screen.findByRole('link', { name: 'Open run #41' });

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by status' }));
    expect(screen.queryByRole('option', { name: 'Suspended' })).not.toBeInTheDocument();
    await userEvent.click(await screen.findByRole('option', { name: 'Failed' }));

    expect(await screen.findByText('No runs with this status.')).toBeInTheDocument();
    expect(lastQuery(spy).get('status')).toBe('failed');
  });

  it('sorts by a column', async () => {
    const spy = answerFetch({ [RUNS_ROUTE]: () => page([buildRun()]) });
    renderTab();

    await userEvent.click(await screen.findByRole('button', { name: /Cost/ }));

    await waitFor(() => expect(lastQuery(spy).get('q[s]')).toBe('cost_cents desc'));
    expect(await screen.findByRole('link', { name: 'Open run #41' })).toBeInTheDocument();
  });

  it('keeps the rows, an opened one included, until the new order arrives', async () => {
    const session = { id: 90, kind: 'session', name: 'Write notes', state: 'finished' } as ListEntry;
    const first = page([buildRun({ sessions: [session] } as Partial<ListEntry>), buildRun({ id: 40 })]);
    let answerSort: (response: Response) => void = () => {};
    vi.spyOn(globalThis, 'fetch')
      .mockResolvedValueOnce(jsonResponse(first))
      .mockReturnValueOnce(new Promise<Response>((resolve) => (answerSort = resolve)));
    renderTab();
    await userEvent.click(await screen.findByRole('button', { name: 'Expand Release pipeline' }));

    await userEvent.click(screen.getByRole('button', { name: /Cost/ }));

    expect(screen.getByText('Write notes')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open run #40' })).toBeInTheDocument();
    expect(screen.queryByLabelText('Loading runs')).not.toBeInTheDocument();

    answerSort(jsonResponse(page([buildRun({ sessions: [session] } as Partial<ListEntry>)])));

    await waitFor(() => expect(screen.queryByRole('link', { name: 'Open run #40' })).not.toBeInTheDocument());
    expect(screen.getByText('Write notes')).toBeInTheDocument();
  });

  it('drops the rows of the old filter when the new one could not be loaded', async () => {
    const answers = [page([buildRun()], 21, 2), jsonResponse({}, 500), page([buildRun({ id: 40, state: 'failed' })])];
    const spy = answerFetch({ [RUNS_ROUTE]: () => answers.shift() });
    renderTab();
    await screen.findByRole('link', { name: 'Open run #41' });

    await userEvent.click(screen.getByRole('combobox', { name: 'Filter by status' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Failed' }));

    expect(await screen.findByRole('alert')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Open run #41' })).not.toBeInTheDocument();
    expect(screen.queryByText('21 runs')).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));

    expect(await screen.findByRole('link', { name: 'Open run #40' })).toBeInTheDocument();
    expect(lastQuery(spy).get('page')).toBe('1');
  });

  it('offers another try when the runs could not be loaded', async () => {
    const answers = [jsonResponse({}, 500), page([buildRun()])];
    answerFetch({ [RUNS_ROUTE]: () => answers.shift() });
    renderTab();

    expect(await screen.findByRole('alert')).toHaveTextContent('The runs could not be loaded.');
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));

    expect(await screen.findByRole('link', { name: 'Open run #41' })).toBeInTheDocument();
  });

  it('refreshes a run that changed', async () => {
    answerFetch({
      [RUNS_ROUTE]: page([buildRun({ state: 'running', completedAt: null })]),
      'GET /company/projects/7/sessions/rows': { entries: [buildRun()] },
    });
    renderTab({ cableStream: 'signed-stream' });
    expect(await screen.findByText('Running')).toBeInTheDocument();
    await waitFor(() => expect(cable).not.toBeNull());

    act(() => cable?.received({ type: 'run_update', id: 41 }));

    expect(await screen.findByText('Completed')).toBeInTheDocument();
  });

  it('says a draft has not run, with no link to the full list', async () => {
    answerFetch({ [RUNS_ROUTE]: page([]) });
    renderTab({ isDraft: true });

    expect(await screen.findByText('This draft has not run yet.')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Open in Sessions & Runs' })).not.toBeInTheDocument();
  });
});
