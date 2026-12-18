import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildBoardField } from 'test/factories/boardField';
import { buildBoardTask } from 'test/factories/boardTask';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';
import type BoardTask from 'types/generated/BoardTask';

import TasksListPage from './TasksListPage';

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

const dev = { id: 1, key: 'DEV', name: 'Dev' };
const qa = { id: 2, key: 'QA', name: 'QA' };

const pageProps = {
  project: { id: 7, name: 'Harbor Lights' },
  boards: [dev, qa],
  projectColumns: [
    { id: 10, name: 'Code review', boards: [dev] },
    { id: 11, name: 'Ready for QA', boards: [dev, qa] },
    { id: 12, name: 'Icebox', boards: [] },
  ],
  viewPresets: [],
  tasksPageSize: 25,
  columns: [],
  boardFields: [],
  boardTags: [],
  epics: [{ id: 40, number: 4, title: 'Billing revamp' }],
  members: [{ id: 1, name: 'Mira Holt' }],
  teams: [],
  currentUserId: 1,
};

const reviewTask = buildBoardTask({
  id: 1,
  number: 12,
  title: 'Refine the export dialog',
  boardColumnId: 10,
  taskType: 'story',
  priority: 'high',
  parentTaskId: 40,
  assigneeName: 'Mira Holt',
});
const sharedTask = buildBoardTask({ id: 2, number: 13, title: 'Check invoice totals', boardColumnId: 11 });
const iceboxTask = buildBoardTask({
  id: 3,
  number: 14,
  title: 'Dark mode for receipts',
  boardColumnId: 12,
  archived: true,
  assigneeName: null,
});

interface Answer {
  rows?: BoardTask[];
  total?: number;
  status?: number;
  requestId?: string;
}

/** Answers the tasks API; `answer` sees each request's query. */
function answerTasks(answer: (query: URLSearchParams) => Answer | Promise<Answer>) {
  return vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
    const url = new URL(String(input), 'http://localhost');
    if (url.pathname !== '/api/v1/projects/7/tasks') throw new Error(`Unexpected request: ${url.pathname}`);
    const { rows = [], total, status = 200, requestId = 'req-1' } = await answer(url.searchParams);
    const body = status === 200 ? rows : { error: 'Something broke' };
    return new Response(JSON.stringify(body), {
      status,
      headers: {
        'Content-Type': 'application/json',
        'X-Total-Count': String(total ?? rows.length),
        'X-Request-Id': requestId,
      },
    });
  });
}

const queries = (spy: ReturnType<typeof answerTasks>) =>
  spy.mock.calls.map(([input]) => new URL(String(input), 'http://localhost').searchParams);

describe('Projects/Tasks/TasksListPage', () => {
  afterEach(() => {
    lastCableHandlers = null;
    vi.restoreAllMocks();
  });

  it('lists every task with the boards and column it sits in, newest change first', async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask, sharedTask, iceboxTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });

    expect(screen.getByRole('heading', { name: 'Tasks' })).toBeInTheDocument();
    const table = await screen.findByRole('table', { name: 'Tasks' });
    const headers = within(table)
      .getAllByRole('columnheader')
      .map((th) => th.textContent);
    expect(headers).toEqual(['#', 'Title', 'Board › Column', 'Assignee', 'Type', 'Priority', 'Epic', 'Updated']);

    const [, first, second, third] = within(table).getAllByRole('row');
    expect(within(first).getByText('#12')).toBeInTheDocument();
    expect(within(first).getByText('Dev › Code review')).toBeInTheDocument();
    expect(within(first).getByText('Mira Holt')).toBeInTheDocument();
    expect(within(first).getByText('story')).toBeInTheDocument();
    expect(within(first).getByText('High')).toBeInTheDocument();
    expect(within(first).getByText('#4 Billing revamp')).toBeInTheDocument();
    expect(within(second).getByText('Dev, QA › Ready for QA')).toBeInTheDocument();
    expect(within(third).getByText('Not on any board › Icebox')).toBeInTheDocument();
    expect(within(third).getByText('Archived')).toBeInTheDocument();

    const [query] = queries(fetchSpy);
    expect(Object.fromEntries(query)).toEqual({ sort: 'updated', view: 'card', limit: '25', offset: '0' });
  });

  it('shows eight skeleton rows until the first page arrives', async () => {
    let release: (answer: Answer) => void = () => {};
    answerTasks(() => new Promise<Answer>((resolve) => (release = resolve)));
    renderAuthedPage(<TasksListPage />, { props: pageProps });

    const skeleton = screen.getByRole('table', { name: 'Loading tasks' });
    expect(within(skeleton).getAllByRole('row')).toHaveLength(9);

    release({ rows: [reviewTask] });
    expect(await screen.findByRole('link', { name: 'Refine the export dialog' })).toBeInTheDocument();
    expect(screen.queryByRole('table', { name: 'Loading tasks' })).not.toBeInTheDocument();
  });

  it('says when the project has no tasks yet', async () => {
    answerTasks(() => ({ rows: [] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });

    expect(await screen.findByText('No tasks in this project yet.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Clear filters' })).not.toBeInTheDocument();
  });

  it('filters by board, "Not on any board" and type, and clears the filters when nothing matches', async () => {
    const fetchSpy = answerTasks((query) => ({ rows: query.has('task_type') ? [] : [reviewTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Board: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'QA' }));
    await userEvent.click(screen.getByRole('option', { name: 'Not on any board' }));
    expect(screen.getByRole('button', { name: 'Board: 2 selected' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Type: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'Bug' }));

    expect(await screen.findByText('No tasks match these filters.')).toBeInTheDocument();
    const last = queries(fetchSpy).at(-1)!;
    expect(last.getAll('board_ids[]')).toEqual(['2']);
    expect(last.get('no_board')).toBe('true');
    expect(last.get('task_type')).toBe('bug');

    await userEvent.click(within(screen.getByText('No tasks match these filters.').parentElement!).getByRole('button'));

    expect(await screen.findByRole('link', { name: 'Refine the export dialog' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Board: All' })).toBeInTheDocument();
    expect(queries(fetchSpy).at(-1)!.has('task_type')).toBe(false);
  });

  it('filters by column, epic, assignee, archived state and search', async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Column: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'Icebox' }));
    await userEvent.click(screen.getByRole('button', { name: 'Epic: All' }));
    await userEvent.click(screen.getByRole('option', { name: '#4 Billing revamp' }));
    await userEvent.click(screen.getByRole('button', { name: 'Assignee: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'Mira Holt' }));
    await userEvent.click(screen.getByRole('radio', { name: 'All' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Search title or #N' }), '#12');

    await waitFor(() => {
      const last = queries(fetchSpy).at(-1)!;
      expect(last.getAll('column_ids[]')).toEqual(['12']);
      expect(last.get('epic_id')).toBe('40');
      expect(last.get('assignee_id')).toBe('1');
      expect(last.get('archived')).toBe('all');
      expect(last.get('search')).toBe('#12');
    });
  });

  it("filters by a task field's value", async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, {
      props: {
        ...pageProps,
        boardFields: [buildBoardField({ key: 'release_notes', label: 'Release notes', fieldType: 'text' })],
      },
    });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Fields: All' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Release notes' }), 'beta');

    await waitFor(() => expect(queries(fetchSpy).at(-1)!.get('fields[release_notes][contains]')).toBe('beta'));
    expect(screen.getByRole('button', { name: 'Fields: 1' })).toBeInTheDocument();
  });

  it('loads the next page with Load more', async () => {
    const fetchSpy = answerTasks((query) =>
      query.get('offset') === '0' ? { rows: [reviewTask, sharedTask], total: 3 } : { rows: [iceboxTask], total: 3 },
    );
    renderAuthedPage(<TasksListPage />, { props: { ...pageProps, tasksPageSize: 2 } });
    await screen.findByRole('link', { name: 'Check invoice totals' });

    await userEvent.click(screen.getByRole('button', { name: 'Load more' }));

    expect(await screen.findByRole('link', { name: 'Dark mode for receipts' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Load more' })).not.toBeInTheDocument();
    expect(queries(fetchSpy).at(-1)!.get('offset')).toBe('2');
    expect(queries(fetchSpy).at(-1)!.get('limit')).toBe('2');
  });

  it('offers Try again and the error ID when the tasks do not load', async () => {
    let fail = true;
    answerTasks(() => (fail ? { status: 500, requestId: 'req-7f3a' } : { rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });

    const user = userEvent.setup();
    expect(await screen.findByText("Couldn't load tasks.")).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Copy error ID' }));
    expect(await navigator.clipboard.readText()).toBe('req-7f3a');
    expect(screen.getByRole('button', { name: 'Copied' })).toBeInTheDocument();

    fail = false;
    await user.click(screen.getByRole('button', { name: 'Try again' }));

    expect(await screen.findByRole('link', { name: 'Refine the export dialog' })).toBeInTheDocument();
  });

  it('opens a task in the drawer over the list, with its number in the URL', async () => {
    answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });

    const link = await screen.findByRole('link', { name: 'Refine the export dialog' });
    expect(link).toHaveAttribute('href', '/company/projects/7/tasks?n=12');
    await userEvent.click(link);

    expect(router.get).toHaveBeenCalledTimes(1);
    expect(router.get).toHaveBeenCalledWith(
      '/company/projects/7/tasks',
      { n: 12 },
      expect.objectContaining({ only: expect.arrayContaining(['selected_task', 'columns_by_board']) }),
    );

    await userEvent.click(within(screen.getByRole('table', { name: 'Tasks' })).getByText('Dev › Code review'));
    expect(router.get).toHaveBeenCalledTimes(2);
  });

  it('shows the task from ?n= in the drawer, and closing it goes back to the list', async () => {
    answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, {
      props: {
        ...pageProps,
        selectedTask: reviewTask,
        taskComments: [],
        taskAssets: [],
        taskActivities: [],
        taskWorkflowRuns: [],
      },
    });

    const drawer = await screen.findByRole('dialog');
    expect(within(drawer).getByText('Refine the export dialog')).toBeInTheDocument();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Close' }));

    expect(router.get).toHaveBeenCalledWith('/company/projects/7/tasks', {}, expect.anything());
  });

  it('applies a saved view, field filters included, and names it on the Presets button', async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, {
      props: {
        ...pageProps,
        boardFields: [buildBoardField({ key: 'story_points', label: 'Story points', fieldType: 'number' })],
        viewPresets: [
          {
            id: 5,
            name: 'Open bugs',
            // As the server sends it: saved snake_case, camelized on the way out, field keys too.
            filters: { task_type: 'bug', board_ids: [1, 2], no_board: true, fields: { story_points: 3 } },
            shared: true,
            userId: 2,
            createdAt: '2026-01-01T00:00:00Z',
          },
        ],
      },
    });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Presets' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: /Open bugs/ }));

    expect(await screen.findByRole('button', { name: 'Open bugs' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Type: Bug' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Board: 3 selected' })).toBeInTheDocument();
    await waitFor(() => {
      const last = queries(fetchSpy).at(-1)!;
      expect(last.getAll('board_ids[]')).toEqual(['1', '2']);
      expect(last.get('no_board')).toBe('true');
      expect(last.get('fields[story_points]')).toBe('3');
    });
  });

  it('saves the current filters as a view with the saved-view keys', async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, { props: pageProps });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Board: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'Dev' }));
    await userEvent.click(screen.getByRole('radio', { name: 'Archived' }));

    // A fresh answer for each request: the list's own refetch after the filter clicks may
    // still be in flight, and one Response's body can be read only once.
    const listTasks = fetchSpy.getMockImplementation()!;
    fetchSpy.mockImplementation(async (input, init) =>
      init?.method === 'POST' ? new Response('{}', { status: 201 }) : listTasks(input, init),
    );
    await userEvent.click(screen.getByRole('button', { name: 'Presets' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Save current filters' }));
    const dialog = await screen.findByRole('dialog', { name: 'Save Filter Preset' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Preset name' }), 'Dev archive');
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'Share with team members' }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalledWith({ only: ['view_presets'] }));
    const [url, init] = fetchSpy.mock.calls.find(([, request]) => request?.method === 'POST')!;
    expect(url).toBe('/api/v1/projects/7/view_presets');
    expect(JSON.parse(String((init as RequestInit).body))).toEqual({
      boardViewPreset: { name: 'Dev archive', shared: true, filters: { board_ids: [1], archived: 'archived' } },
    });
  });

  it('lets a viewer read and filter, but not save a view', async () => {
    answerTasks(() => ({ rows: [reviewTask] }));
    renderAuthedPage(<TasksListPage />, {
      props: { ...pageProps, projectPermissions: { canExecute: false, canManage: false, canManageCompany: false } },
    });
    await screen.findByRole('link', { name: 'Refine the export dialog' });

    await userEvent.click(screen.getByRole('button', { name: 'Type: All' }));
    await userEvent.click(screen.getByRole('option', { name: 'Bug' }));
    await userEvent.click(screen.getByRole('button', { name: 'All Bugs' }));

    expect(await screen.findByRole('menuitem', { name: 'My Work' })).toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: 'Save current filters' })).not.toBeInTheDocument();
  });

  it('reloads the rows it shows when the project tasks change', async () => {
    const fetchSpy = answerTasks(() => ({ rows: [reviewTask, sharedTask], total: 2 }));
    renderAuthedPage(<TasksListPage />, { props: { ...pageProps, cableStream: 'signed-tasks', tasksPageSize: 2 } });
    await screen.findByRole('link', { name: 'Check invoice totals' });
    await waitFor(() => expect(lastCableHandlers).not.toBeNull());

    fetchSpy.mockClear();
    lastCableHandlers!.received({ type: 'refresh' });

    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(1), { timeout: 2500 });
    expect(queries(fetchSpy)[0].get('offset')).toBe('0');
    expect(router.reload).toHaveBeenCalledWith({ only: expect.arrayContaining(['project_columns', 'boards']) });
  });

  it('reloads more than 100 shown rows in requests of at most 100', async () => {
    const many = Array.from({ length: 120 }, (_, i) =>
      buildBoardTask({ id: 100 + i, number: 100 + i, title: `Task ${i}`, boardColumnId: 10 }),
    );
    const fetchSpy = answerTasks((query) => {
      const offset = Number(query.get('offset'));
      return { rows: many.slice(offset, offset + Number(query.get('limit'))), total: many.length };
    });
    renderAuthedPage(<TasksListPage />, { props: { ...pageProps, cableStream: 'signed-tasks', tasksPageSize: 60 } });
    await screen.findByRole('link', { name: 'Task 59' });
    await userEvent.click(screen.getByRole('button', { name: 'Load more' }));
    await screen.findByRole('link', { name: 'Task 119' });

    fetchSpy.mockClear();
    lastCableHandlers!.received({ type: 'refresh' });

    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(2), { timeout: 2500 });
    expect(queries(fetchSpy).map((q) => [q.get('offset'), q.get('limit')])).toEqual([
      ['0', '100'],
      ['100', '20'],
    ]);
    expect(screen.getByRole('link', { name: 'Task 119' })).toBeInTheDocument();
  });
});
