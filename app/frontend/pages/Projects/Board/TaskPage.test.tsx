import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { fireEvent } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildBoardTask } from 'test/factories/boardTask';
import { buildTaskComment } from 'test/factories/taskComment';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';
import type BoardTask from 'types/generated/BoardTask';

import TaskPage from './TaskPage';

const project = { id: 7, name: 'Falcon Initiative' };

const pageProps = (task: Partial<BoardTask> = {}) => ({
  project,
  selectedTask: buildBoardTask({
    id: 3,
    number: 27,
    title: 'Performance evaluations: add statuses',
    description: '## Background\n\nRequest from Slack.',
    boardColumnId: 100,
    ...task,
  }),
  columns: [buildBoardColumn({ id: 100, name: 'Backlog', position: 0 })],
  members: [],
  taskComments: [],
  taskAssets: [],
  taskActivities: [],
  taskWorkflowRuns: [],
});

describe('Projects/Board/TaskPage', () => {
  beforeEach(() => vi.mocked(router.visit).mockClear());

  it('shows the whole task with a way back to the board, and no drawer controls', () => {
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    expect(screen.getByText('Performance evaluations: add statuses')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Background' })).toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'Column' })).toHaveValue('Backlog');
    expect(screen.getByRole('link', { name: 'Tasks' })).toHaveAttribute('href', '/company/projects/7/board');
    expect(screen.queryByRole('button', { name: 'Close' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Expand' })).not.toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Open as page' })).not.toBeInTheDocument();
  });

  it('keeps the title above the tabs and edits title and description separately', async () => {
    const fetchSpy = answerFetch({ 'PATCH /api/v1/projects/7/tasks/3': {} });
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    await userEvent.click(screen.getByRole('tab', { name: /Comments/ }));
    expect(screen.getByTestId('task-title')).toHaveTextContent('Performance evaluations: add statuses');

    await userEvent.click(screen.getByRole('tab', { name: /Details/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Edit title' }));
    expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
    await userEvent.type(screen.getByRole('textbox', { name: 'Title' }), ' v2');
    await userEvent.click(screen.getByRole('button', { name: 'Save title' }));

    await waitFor(() => {
      const call = fetchSpy.mock.calls.find(([, init]) => (init as RequestInit | undefined)?.method === 'PATCH');
      expect(call).toBeTruthy();
      expect(JSON.parse((call![1] as RequestInit).body as string)).toEqual({
        boardTask: { title: 'Performance evaluations: add statuses v2' },
      });
    });
  });

  it('cancels a description edit without a request', async () => {
    const fetchSpy = answerFetch({});
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Edit description' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Description' }), ' more');
    await userEvent.click(screen.getByRole('button', { name: 'Cancel description' }));

    expect(screen.queryByRole('textbox', { name: 'Description' })).not.toBeInTheDocument();
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it('copies the link to this page', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    await user.click(screen.getByRole('button', { name: 'Copy link to task' }));

    expect(await navigator.clipboard.readText()).toBe(`${window.location.origin}/company/projects/7/tasks/27`);
  });

  it('opens a comment link on the Comments tab with that comment highlighted', () => {
    const pageUrl = window.location.href;
    window.history.replaceState(null, '', '#comment-5');

    renderAuthedPage(<TaskPage />, {
      props: {
        ...pageProps(),
        taskComments: [
          buildTaskComment({ id: 4, body: 'Should statuses be per team?' }),
          buildTaskComment({ id: 5, body: 'No, one list for the company' }),
        ],
      },
    });
    window.history.replaceState(null, '', pageUrl);

    expect(screen.getByRole('tab', { name: /Comments/ })).toHaveAttribute('aria-selected', 'true');
    expect(screen.getByRole('article', { current: 'location' })).toHaveTextContent('No, one list for the company');
  });

  it('says when the task is archived', () => {
    renderAuthedPage(<TaskPage />, { props: pageProps({ archived: true }) });

    expect(screen.getByText('Archived')).toBeInTheDocument();
  });

  it('returns to the board once the task is deleted', async () => {
    const fetchSpy = answerFetch({ 'DELETE /api/v1/projects/7/tasks/3': {} });
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Delete' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith('/company/projects/7/board'));
    fetchSpy.mockRestore();
  });

  describe('assets tab upload', () => {
    const file = (name: string) => new File(['x'], name, { type: 'text/plain' });
    const postedNames = (spy: ReturnType<typeof answerFetch>) =>
      spy.mock.calls.map(([, init]) => (init?.body as FormData).get('task_asset[name]')).sort();

    const openAssets = async (props: Record<string, unknown> = {}) => {
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, { props: { ...pageProps(), ...props } });
      await user.click(screen.getByRole('tab', { name: /Assets/ }));
      return user;
    };

    beforeEach(() => {
      vi.mocked(router.reload).mockClear();
      notifications.clean();
    });

    it('attaches every dropped file and reloads once', async () => {
      const fetchSpy = answerFetch({ 'POST /api/v1/projects/7/tasks/3/assets': {} });
      await openAssets();

      fireEvent.drop(screen.getByText('Click to select files or drag & drop'), {
        dataTransfer: { files: [file('a.txt'), file('b.txt'), file('c.txt')] },
      });

      await waitFor(() => expect(router.reload).toHaveBeenCalledTimes(1));
      expect(postedNames(fetchSpy)).toEqual(['a.txt', 'b.txt', 'c.txt']);
    });

    it('attaches every file picked from the drop zone', async () => {
      const fetchSpy = answerFetch({ 'POST /api/v1/projects/7/tasks/3/assets': {} });
      const user = await openAssets();

      await user.upload(screen.getByLabelText('Select files'), [file('a.txt'), file('b.txt')]);

      await waitFor(() => expect(router.reload).toHaveBeenCalledTimes(1));
      expect(postedNames(fetchSpy)).toEqual(['a.txt', 'b.txt']);
    });

    it('still uploads a single file', async () => {
      const fetchSpy = answerFetch({ 'POST /api/v1/projects/7/tasks/3/assets': {} });
      await openAssets();

      fireEvent.drop(screen.getByText('Click to select files or drag & drop'), {
        dataTransfer: { files: [file('only.txt')] },
      });

      await waitFor(() => expect(router.reload).toHaveBeenCalledTimes(1));
      expect(postedNames(fetchSpy)).toEqual(['only.txt']);
    });

    it('reports failed files and still reloads', async () => {
      answerFetch({
        'POST /api/v1/projects/7/tasks/3/assets': (init?: RequestInit) =>
          (init?.body as FormData).get('task_asset[name]') === 'bad.txt'
            ? new Response(JSON.stringify({ error: 'File is too large' }), {
                status: 422,
                headers: { 'Content-Type': 'application/json' },
              })
            : {},
      });
      await openAssets();

      fireEvent.drop(screen.getByText('Click to select files or drag & drop'), {
        dataTransfer: { files: [file('a.txt'), file('bad.txt')] },
      });

      expect(await screen.findByText('1 of 2 files failed to upload')).toBeInTheDocument();
      expect(screen.getByText('bad.txt: File is too large')).toBeInTheDocument();
      expect(router.reload).toHaveBeenCalledTimes(1);
    });

    it('names the file when a single upload is refused', async () => {
      answerFetch({
        'POST /api/v1/projects/7/tasks/3/assets': new Response(JSON.stringify({ error: 'File is too large' }), {
          status: 422,
          headers: { 'Content-Type': 'application/json' },
        }),
      });
      await openAssets();

      fireEvent.drop(screen.getByText('Click to select files or drag & drop'), {
        dataTransfer: { files: [file('huge.bin')] },
      });

      expect(await screen.findByText('huge.bin: File is too large')).toBeInTheDocument();
      expect(screen.queryByText(/files failed to upload/)).not.toBeInTheDocument();
    });

    it('hides the drop zone without execute permission', async () => {
      await openAssets({ projectPermissions: { canExecute: false, canManage: false } });

      expect(screen.queryByText('Click to select files or drag & drop')).not.toBeInTheDocument();
    });
  });
});
