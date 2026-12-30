import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { answerFetch } from 'test/fetchStub';
import { act, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import type { ListEntry } from './listEntry';
import SessionsRunsPage, { type SessionsRunsPageProps } from './SessionsRunsPage';

type CableHandlers = { received: (data: Record<string, unknown>) => void };
let lastCableHandlers: CableHandlers | null = null;
vi.mock('shared/lib/actionCableConsumer', () => ({
  getConsumer: () => ({
    subscriptions: {
      create: (_params: unknown, handlers: CableHandlers) => {
        lastCableHandlers = handlers;
        return { unsubscribe: vi.fn() };
      },
    },
  }),
}));

const project = { id: 7, name: 'Falcon Project' };

function buildSessionEntry(overrides: Partial<ListEntry> = {}): ListEntry {
  return {
    id: 2009,
    kind: 'session',
    name: 'Refactor onboarding status chips',
    state: 'finished',
    sessionType: 'agent_session',
    agentType: 'claude_code',
    mode: 'interactive',
    totalTokens: 228_700,
    costCents: 17,
    startedAt: '2026-06-26T10:00:00Z',
    finishedAt: '2026-06-26T10:03:00Z',
    createdAt: '2026-06-26T09:59:00Z',
    userName: 'Artem Petrov',
    viewable: true,
    ...overrides,
  } as ListEntry;
}

function buildRunEntry(overrides: Partial<ListEntry> = {}): ListEntry {
  return {
    id: 1443,
    kind: 'run',
    name: 'Weekly GA report',
    state: 'completed',
    agentType: 'claude_code',
    mode: 'non_interactive',
    totalTokens: 4_700_000,
    costCents: 478,
    startedAt: '2026-06-23T10:00:00Z',
    executionStartedAt: '2026-06-23T10:00:00Z',
    completedAt: '2026-06-23T10:11:00Z',
    createdAt: '2026-06-23T09:59:00Z',
    userName: 'Artem Petrov',
    stepsCompleted: 1,
    stepsTotal: 1,
    failedSkippedSteps: [],
    sessions: [
      {
        id: 1986,
        kind: 'session',
        name: 'GA report — session #1986',
        state: 'finished',
        agentType: 'claude_code',
        mode: 'interactive',
        totalTokens: 4_700_000,
        costCents: 478,
        startedAt: '2026-06-23T10:00:00Z',
        finishedAt: '2026-06-23T10:11:00Z',
        createdAt: '2026-06-23T09:59:00Z',
        userName: 'Artem Petrov',
        viewable: true,
      },
    ],
    ...overrides,
  } as ListEntry;
}

// Inertia hands page props to the component; the harness only seeds usePage(),
// so page props are spread onto the element as well.
function seed(props: Partial<SessionsRunsPageProps> = {}): SessionsRunsPageProps {
  return {
    project,
    entries: [buildSessionEntry(), buildRunEntry()],
    filters: { type: 'all' as const },
    total: 2,
    userOptions: [{ id: 3, name: 'Artem Petrov' }],
    ...props,
  };
}

function renderWith(props: SessionsRunsPageProps) {
  return renderAuthedPage(<SessionsRunsPage {...props} />, { props: props as unknown as Record<string, unknown> });
}

describe('Projects/Sessions/SessionsRunsPage', () => {
  it('offers Restore on a suspended session its viewer may restore, and opens the new session', async () => {
    const expires = new Date(Date.now() + 3 * 24 * 60 * 60 * 1000 - 60_000).toISOString();
    const fetchSpy = answerFetch({ 'POST /api/v1/terminal_sessions/:id/restore': { id: 2100, projectId: 7 } });
    renderWith(
      seed({
        entries: [
          buildSessionEntry({ state: 'suspended', restorable: true, restoreExpiresAt: expires } as Partial<ListEntry>),
        ],
        total: 1,
      }),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Restore session #2009' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith('/company/projects/7/sessions/2100'));
    fetchSpy.mockRestore();
  });

  it('lists standalone sessions and workflow runs in one table', () => {
    renderWith(seed());

    expect(screen.getByRole('heading', { name: 'Sessions & Runs' })).toBeInTheDocument();
    expect(screen.getByText('Refactor onboarding status chips')).toBeInTheDocument();
    expect(screen.getByText('Weekly GA report')).toBeInTheDocument();
    // The kind is stated on the row rather than left to the reader to infer;
    // the sub-line reads "#id · kind [· n/m sessions]".
    expect(screen.getByText(/#2009.*Standalone session/)).toBeInTheDocument();
    expect(screen.getByText(/#1443.*Run.*1\/1 session/)).toBeInTheDocument();
    expect(screen.getByText('2 entries')).toBeInTheDocument();
  });

  it('labels the run counter as sessions', () => {
    renderWith(seed({ entries: [buildRunEntry({ stepsCompleted: 2, stepsTotal: 3 })] }));

    expect(screen.getByText(/#1443.*Run.*2\/3 sessions/)).toBeInTheDocument();
  });

  it("keeps a run's sessions folded under it until the row is expanded", async () => {
    renderWith(seed());

    expect(screen.queryByText('GA report — session #1986')).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /expand weekly ga report/i }));

    expect(screen.getByText('GA report — session #1986')).toBeInTheDocument();
  });

  it('does not offer an expander for a standalone session', () => {
    renderWith(seed({ entries: [buildSessionEntry()] }));

    expect(screen.queryByRole('button', { name: /expand/i })).not.toBeInTheDocument();
  });

  it('opens a row and links each row to its detail page', async () => {
    renderWith(seed());

    expect(screen.getByRole('link', { name: 'Open session #2009' })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions/2009',
    );
    expect(screen.getByRole('link', { name: 'Open run #1443' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/1443',
    );

    await userEvent.click(screen.getByText('Refactor onboarding status chips'));
    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/sessions/2009');
  });

  it('locks a row whose owner keeps that session private', () => {
    renderWith(seed({ entries: [buildSessionEntry({ viewable: false, name: 'Interactive session' })] }));

    expect(screen.getByLabelText('Session #2009 is private')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /open session/i })).not.toBeInTheDocument();
  });

  it('links the user when there is one and keeps a deleted user as plain text', () => {
    renderWith(
      seed({
        entries: [
          buildSessionEntry({ userId: 3 }),
          buildRunEntry({ userId: null, userName: 'Deleted user', sessions: [] }),
        ],
      }),
    );

    expect(screen.getByRole('link', { name: 'Artem Petrov' })).toHaveAttribute('href', '/company/user/3');
    expect(screen.getByText('Deleted user')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Deleted user' })).not.toBeInTheDocument();
  });

  it("names the team a run's owner was picked from", () => {
    renderWith(
      seed({ entries: [buildRunEntry({ userId: 3, userName: 'Anna Lee', teamName: 'Planner', sessions: [] })] }),
    );

    expect(screen.getByText(/^Planner →/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Anna Lee' })).toHaveAttribute('href', '/company/user/3');
  });

  it('links a run to the board task it was started for', () => {
    renderWith(
      seed({
        entries: [buildRunEntry({ task: { number: 12, title: 'Fix the login redirect' }, sessions: [] })],
      }),
    );

    expect(screen.getByRole('link', { name: 'Task #12 Fix the login redirect' })).toHaveAttribute(
      'href',
      '/company/projects/7/tasks/12',
    );
  });

  it('marks a completed run that went on past a failed step, and names the step on hover', async () => {
    renderWith(seed({ entries: [buildRunEntry({ failedSkippedSteps: ['Stakeholder research'], sessions: [] })] }));

    const chip = screen.getByLabelText(/^1 step failed/);
    expect(chip).toHaveTextContent('1');

    await userEvent.hover(chip);

    expect(await screen.findByRole('tooltip')).toHaveTextContent(
      '1 step failed. Stakeholder research failed and was skipped. The run went on without it.',
    );
  });

  it('counts and names every step a run went on without', () => {
    renderWith(
      seed({ entries: [buildRunEntry({ failedSkippedSteps: ['Research', 'Enrich', 'Score'], sessions: [] })] }),
    );

    expect(
      screen.getByLabelText(
        '3 steps failed: Research, Enrich and Score failed and were skipped. The run went on without them.',
      ),
    ).toHaveTextContent('3');
  });

  it('marks nothing on a run with no failed steps', () => {
    renderWith(seed({ entries: [buildRunEntry({ sessions: [] })] }));

    expect(screen.queryByLabelText(/steps? failed/)).not.toBeInTheDocument();
  });

  it('names no task for a run started outside the board', () => {
    renderWith(seed({ entries: [buildRunEntry({ task: null, sessions: [] })] }));

    expect(screen.queryByRole('link', { name: /^Task #/ })).not.toBeInTheDocument();
  });

  it('navigates with the chosen type when a type tab is clicked', async () => {
    renderWith(seed());

    await userEvent.click(screen.getByRole('tab', { name: 'Workflow runs' }));

    expect(router.get).toHaveBeenCalledWith(
      '/company/projects/7/sessions',
      expect.objectContaining({ type: 'run' }),
      expect.objectContaining({ preserveState: true }),
    );
  });

  it('offers both create actions on the All tab', () => {
    renderWith(seed());

    expect(screen.getByRole('button', { name: /run workflow/i })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /new session/i })).toBeInTheDocument();
  });

  it('offers only Run workflow on the Workflow runs tab', () => {
    renderWith(seed({ filters: { type: 'run' } }));

    expect(screen.getByRole('button', { name: /run workflow/i })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /new session/i })).not.toBeInTheDocument();
  });

  it('offers only New Session on the Standalone tab', () => {
    renderWith(seed({ filters: { type: 'solo' } }));

    expect(screen.queryByRole('button', { name: /run workflow/i })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: /new session/i })).toBeInTheDocument();
  });

  it('applies the agent filter through the query string', async () => {
    renderWith(seed());

    await userEvent.click(screen.getByPlaceholderText('Agent'));
    await userEvent.click(await screen.findByRole('option', { name: 'Codex' }));

    expect(router.get).toHaveBeenCalledWith(
      '/company/projects/7/sessions',
      expect.objectContaining({ agent_type: 'codex' }),
      expect.anything(),
    );
  });

  it('still names a past session on a runtime Flow has retired, with its logo and a filter for it', async () => {
    renderWith(seed({ entries: [buildSessionEntry({ agentType: 'gemini_cli' } as Partial<ListEntry>)], total: 1 }));

    const row = within(screen.getByRole('link', { name: /Gemini CLI/ }));
    expect(row.getByRole('presentation')).toHaveAttribute('src', expect.stringContaining('gemini'));

    await userEvent.click(screen.getByPlaceholderText('Agent'));
    await userEvent.click(await screen.findByRole('option', { name: 'Gemini CLI' }));

    expect(router.get).toHaveBeenCalledWith(
      '/company/projects/7/sessions',
      expect.objectContaining({ agent_type: 'gemini_cli' }),
      expect.anything(),
    );
  });

  it('sorts by a column through q[s], highest first, and flips on a second click', async () => {
    const { unmount } = renderWith(seed());

    await userEvent.click(screen.getByRole('button', { name: 'Cost' }));
    expect(router.get).toHaveBeenLastCalledWith(
      '/company/projects/7/sessions',
      { type: 'all', q: { s: 'cost_cents desc' } },
      expect.anything(),
    );
    unmount();

    renderWith(seed({ query: { s: 'cost_cents desc' } }));
    await userEvent.click(screen.getByRole('button', { name: 'Cost, sorted descending' }));
    expect(router.get).toHaveBeenLastCalledWith(
      '/company/projects/7/sessions',
      { type: 'all', q: { s: 'cost_cents asc' } },
      expect.anything(),
    );
  });

  it('keeps the sort and date range when another filter changes', async () => {
    renderWith(
      seed({
        query: { s: 'duration_seconds desc', createdFrom: '2026-09-24', createdUntil: '2026-10-01' },
        workflowOptions: [{ id: 12, name: 'Weekly GA report' }],
      }),
    );

    await userEvent.click(screen.getByPlaceholderText('Workflow'));
    await userEvent.click(await screen.findByRole('option', { name: 'Weekly GA report' }));

    expect(router.get).toHaveBeenLastCalledWith(
      '/company/projects/7/sessions',
      {
        type: 'all',
        workflow_id: '12',
        q: { s: 'duration_seconds desc', created_from: '2026-09-24', created_until: '2026-10-01' },
      },
      expect.anything(),
    );
  });

  it('narrows the list to the runs of a board task', async () => {
    renderWith(seed({ taskOptions: [{ number: 12, title: 'Fix the login redirect' }] }));

    await userEvent.click(screen.getByPlaceholderText('Task'));
    await userEvent.click(await screen.findByRole('option', { name: '#12 Fix the login redirect' }));

    expect(router.get).toHaveBeenLastCalledWith(
      '/company/projects/7/sessions',
      { type: 'all', task_number: '12' },
      expect.anything(),
    );
  });

  it('offers no task filter on the Standalone tab', () => {
    renderWith(seed({ filters: { type: 'solo' }, taskOptions: [{ number: 12, title: 'Fix the login redirect' }] }));

    expect(screen.queryByPlaceholderText('Task')).not.toBeInTheDocument();
  });

  it('offers no workflow filter on the Standalone tab', () => {
    renderWith(seed({ filters: { type: 'solo' }, workflowOptions: [{ id: 12, name: 'Weekly GA report' }] }));

    expect(screen.queryByPlaceholderText('Workflow')).not.toBeInTheDocument();
  });

  it('says the filters matched nothing when only a date range is set', () => {
    renderWith(seed({ entries: [], total: 0, query: { createdFrom: '2026-09-24', createdUntil: '2026-10-01' } }));

    expect(screen.getByText('No sessions match these filters.')).toBeInTheDocument();
  });

  it('says the project is empty when nothing has run in it', () => {
    renderWith(seed({ entries: [], total: 0 }));

    expect(screen.getByText('Nothing has run in this project yet.')).toBeInTheDocument();
  });

  it('says the filters matched nothing when a filter is applied', () => {
    renderWith(seed({ entries: [], total: 0, filters: { type: 'all', status: 'failed' } }));

    expect(screen.getByText('No sessions match these filters.')).toBeInTheDocument();
  });

  it('reports tokens, cost and duration in the data columns', () => {
    renderWith(seed({ entries: [buildRunEntry()] }));

    expect(screen.getByText('4.7M')).toBeInTheDocument();
    expect(screen.getByText('$4.78')).toBeInTheDocument();
    expect(screen.getByText('11m 0s')).toBeInTheDocument();
  });

  it("times a run from its first step leaving the queue, not from the run's start", () => {
    renderWith(
      seed({
        entries: [
          buildRunEntry({
            startedAt: '2026-06-23T10:00:00Z',
            executionStartedAt: '2026-06-23T10:10:00Z',
            completedAt: '2026-06-23T10:15:00Z',
          }),
        ],
      }),
    );

    expect(screen.getByText('5m 0s')).toBeInTheDocument();
    expect(screen.queryByText('15m 0s')).not.toBeInTheDocument();
  });

  describe('live updates', () => {
    afterEach(() => {
      lastCableHandlers = null;
      vi.useRealTimers();
      vi.restoreAllMocks();
    });

    async function signal(data: Record<string, unknown>) {
      await act(async () => {
        vi.advanceTimersByTime(100);
      });
      await act(async () => {
        lastCableHandlers!.received(data);
        vi.advanceTimersByTime(300);
      });
      vi.useRealTimers();
    }

    it('refreshes a run when one of its step sessions changes', async () => {
      vi.useFakeTimers();
      const fetchSpy = vi
        .spyOn(globalThis, 'fetch')
        .mockResolvedValue(
          new Response(JSON.stringify({ entries: [buildRunEntry({ state: 'failed' })] }), { status: 200 }),
        );
      renderWith(seed({ cableStream: 'signed-project' }));
      const failedBefore = screen.queryAllByText('Failed').length;

      await signal({ type: 'session_update', id: 1986 });

      expect(String(fetchSpy.mock.calls[0][0])).toBe('/company/projects/7/sessions/rows?run_ids%5B%5D=1443');
      await waitFor(() => expect(screen.queryAllByText('Failed')).toHaveLength(failedBefore + 1));
    });

    it('refreshes a standalone session row by its own id', async () => {
      vi.useFakeTimers();
      const fetchSpy = vi
        .spyOn(globalThis, 'fetch')
        .mockResolvedValue(
          new Response(JSON.stringify({ entries: [buildSessionEntry({ state: 'failed' })] }), { status: 200 }),
        );
      renderWith(seed({ cableStream: 'signed-project' }));
      const failedBefore = screen.queryAllByText('Failed').length;

      await signal({ type: 'session_update', id: 2009 });

      expect(String(fetchSpy.mock.calls[0][0])).toBe('/company/projects/7/sessions/rows?session_ids%5B%5D=2009');
      await waitFor(() => expect(screen.queryAllByText('Failed')).toHaveLength(failedBefore + 1));
    });

    it('ignores an update for something this list does not show', async () => {
      vi.useFakeTimers();
      const fetchSpy = vi.spyOn(globalThis, 'fetch');
      renderWith(seed({ cableStream: 'signed-project' }));

      await signal({ type: 'run_update', id: 9999 });

      expect(fetchSpy).not.toHaveBeenCalled();
    });
  });
});
