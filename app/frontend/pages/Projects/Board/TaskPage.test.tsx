import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { fireEvent } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildBoardField } from 'test/factories/boardField';
import { buildBoardTask } from 'test/factories/boardTask';
import { buildTaskComment, buildTaskCommentMention } from 'test/factories/taskComment';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';
import type BoardTask from 'types/generated/BoardTask';

import { companyProjectBoardByKeyPath } from 'shared/routes';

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

  it('shows the whole task with a way back to the Tasks list, and no drawer controls', () => {
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    expect(screen.getByText('Performance evaluations: add statuses')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Background' })).toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'Column' })).toHaveValue('Backlog');
    expect(screen.getByRole('link', { name: 'Tasks' })).toHaveAttribute('href', '/company/projects/7/tasks');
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

  it("shows the board's own fields and saves one when its input is left, sending only that field", async () => {
    const fetchSpy = answerFetch({ 'PATCH /api/v1/projects/7/tasks/3': {} });
    renderAuthedPage(<TaskPage />, {
      props: {
        ...pageProps({ fields: { stage: 'pilot', hours: 12 } }),
        boardFields: [
          buildBoardField({ id: 1, key: 'stage', label: 'Stage', fieldType: 'enum', options: ['pilot', 'live'] }),
          buildBoardField({ id: 2, key: 'hours', label: 'Hours', fieldType: 'number' }),
          buildBoardField({ id: 3, key: 'notes', label: 'Owner notes', fieldType: 'text' }),
        ],
      },
    });

    expect(screen.getByRole('combobox', { name: 'Stage' })).toHaveValue('pilot');
    expect(screen.getByRole('textbox', { name: 'Hours' })).toHaveValue('12');
    await userEvent.type(screen.getByRole('textbox', { name: 'Owner notes' }), 'Keep it small');
    await userEvent.tab();

    await waitFor(() => {
      const call = fetchSpy.mock.calls.find(([, init]) => (init as RequestInit | undefined)?.method === 'PATCH');
      expect(JSON.parse((call![1] as RequestInit).body as string)).toEqual({
        boardTask: { fields: { notes: 'Keep it small' } },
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

  describe('@mentions in comments', () => {
    const people = {
      members: [
        { id: 1, name: 'Dana Scout' },
        { id: 2, name: 'Ana Ruiz' },
      ],
      teams: [{ id: 5, name: 'Design', memberIds: [3] }],
      currentUserId: 1,
    };

    it('offers the project’s people and teams after @ and posts the picked one as a mention', async () => {
      const fetchSpy = answerFetch({ 'POST /api/v1/projects/7/tasks/3/comments': {} });
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, { props: { ...pageProps(), ...people } });
      await user.click(screen.getByRole('tab', { name: /Comments/ }));

      const field = screen.getByRole('textbox', { name: 'Comment' });
      await user.type(field, 'Which provider, @an');
      const options = within(await screen.findByRole('listbox')).getAllByRole('option');
      expect(options.map((o) => o.textContent)).toEqual(['Ana Ruiz']);
      await user.click(options[0]);
      expect(field).toHaveTextContent('Which provider, @Ana Ruiz');

      await user.keyboard('and @des');
      await user.click(await screen.findByRole('option', { name: /Design/ }));
      await user.click(screen.getByRole('button', { name: 'Send' }));

      await waitFor(() => {
        const [, init] = fetchSpy.mock.calls[0];
        expect(JSON.parse((init as RequestInit).body as string).taskComment.body).toBe(
          'Which provider, @[Ana Ruiz](user:2) and @[Design](team:5)',
        );
      });
    });

    it('shows who a comment waits on, lets the person asked mark it answered, and shows who answered', async () => {
      const fetchSpy = answerFetch({ 'PATCH /api/v1/projects/7/tasks/3/mentions/31': {} });
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, {
        props: {
          ...pageProps(),
          ...people,
          currentUserId: 2,
          taskComments: [
            buildTaskComment({
              id: 4,
              authorId: 1,
              body: '@[Ana Ruiz](user:2) and @[Design](team:5): mockups? cc @[Kim](user:99)',
              mentions: [
                buildTaskCommentMention({ id: 31, userId: 2, name: 'Ana Ruiz' }),
                buildTaskCommentMention({
                  id: 32,
                  kind: 'team',
                  userId: null,
                  teamId: 5,
                  name: 'Design',
                  resolvedAt: '2026-01-03T00:00:00Z',
                  resolvedByName: 'Sam Lee',
                }),
              ],
            }),
          ],
        },
      });
      await user.click(screen.getByRole('tab', { name: /Comments/ }));

      const comment = screen.getByRole('article');
      expect(comment).toHaveTextContent('@Ana Ruiz and @Design: mockups? cc @Kim');
      expect(within(comment).queryByRole('link')).not.toBeInTheDocument();
      expect(comment).toHaveTextContent('Waiting on Ana Ruiz');
      expect(comment).toHaveTextContent('Design answered by Sam Lee');

      await user.click(within(comment).getByRole('button', { name: 'Mark answered' }));

      await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(1));
      expect(router.reload).toHaveBeenCalledWith({ only: ['task_comments'] });
    });

    it('offers Mark answered to no one but the person asked, their team and the asker', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, {
        props: {
          ...pageProps(),
          ...people,
          currentUserId: 8,
          taskComments: [
            buildTaskComment({
              authorId: 1,
              body: '@[Ana Ruiz](user:2) ok?',
              mentions: [buildTaskCommentMention({ userId: 2 })],
            }),
          ],
        },
      });
      await user.click(screen.getByRole('tab', { name: /Comments/ }));

      expect(screen.getByRole('article')).toHaveTextContent('Waiting on Ana Ruiz');
      expect(screen.queryByRole('button', { name: 'Mark answered' })).not.toBeInTheDocument();
    });
  });

  describe('replies', () => {
    const now = new Date().toISOString();
    // Newest first, as the server sends them.
    const comments = [
      buildTaskComment({ id: 6, parentId: 4, authorId: 2, authorName: 'Ana Ruiz', body: 'Google only' }),
      buildTaskComment({ id: 5, authorId: 1, createdAt: now, body: 'Unrelated: the deploy is done' }),
      buildTaskComment({ id: 4, authorId: 1, createdAt: now, body: 'Which provider?' }),
    ];

    it('shows a reply under the comment that starts its thread, and a reply to it joins that thread', async () => {
      const fetchSpy = answerFetch({ 'POST /api/v1/projects/7/tasks/3/comments': {} });
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, { props: { ...pageProps(), taskComments: comments, currentUserId: 1 } });
      await user.click(screen.getByRole('tab', { name: /Comments/ }));

      const [unrelated, start, reply] = screen.getAllByRole('article');
      expect(unrelated).toHaveTextContent('Unrelated: the deploy is done');
      expect(start).toHaveTextContent('Which provider?');
      expect(reply).toHaveTextContent('Google only');

      await user.click(within(reply).getByRole('button', { name: 'Reply' }));
      await user.type(screen.getByRole('textbox', { name: 'Reply' }), 'Thanks');
      await user.click(screen.getByRole('button', { name: 'Send reply' }));

      await waitFor(() => {
        const [, init] = fetchSpy.mock.calls[0];
        expect(JSON.parse((init as RequestInit).body as string)).toEqual({
          taskComment: { body: 'Thanks', tags: [], parentId: 4 },
        });
      });
      await waitFor(() => expect(screen.queryByRole('textbox', { name: 'Reply' })).not.toBeInTheDocument());
    });

    it('offers no Delete on a comment that has replies', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<TaskPage />, { props: { ...pageProps(), taskComments: comments, currentUserId: 1 } });
      await user.click(screen.getByRole('tab', { name: /Comments/ }));

      const [unrelated, start] = screen.getAllByRole('article');
      expect(within(unrelated).getByRole('button', { name: 'Delete comment' })).toBeInTheDocument();
      expect(within(start).getByRole('button', { name: /Edit/ })).toBeInTheDocument();
      expect(within(start).queryByRole('button', { name: 'Delete comment' })).not.toBeInTheDocument();
    });
  });

  describe('in a project with several boards', () => {
    const qa = { key: 'QA', name: 'QA' };
    const severalBoards = {
      ...pageProps({ boardColumnId: 400 }),
      selectedTask: { ...pageProps({ boardColumnId: 400 }).selectedTask, columnBoards: [qa] },
      columns: [buildBoardColumn({ id: 400, name: 'Testing', position: 0 })],
      boards: [{ key: 'DEV', name: 'Dev' }, qa],
      columnsByBoard: [
        { board: qa, columns: [{ id: 400, name: 'Testing', triggerMode: null }] },
        { board: { key: 'DEV', name: 'Dev' }, columns: [{ id: 100, name: 'Backlog', triggerMode: null }] },
        { board: null, columns: [{ id: 500, name: 'Icebox', triggerMode: null }] },
      ],
      taskJourney: [
        {
          column: { id: 400, name: 'Testing', boards: [qa] },
          at: '2026-12-12T09:00:00Z',
          created: false,
          actorType: 'human',
          actorName: 'Dana Scout',
          workflowRun: null,
        },
        {
          column: { id: 100, name: 'Backlog', boards: [{ key: 'DEV', name: 'Dev' }] },
          at: '2026-12-10T08:00:00Z',
          created: true,
          actorType: null,
          actorName: null,
          workflowRun: null,
        },
      ],
    };

    it('shows the boards the task is on and offers every project column grouped by board', async () => {
      renderAuthedPage(<TaskPage />, { props: severalBoards });

      expect(
        screen.getByRole('link', { name: 'QA. From its column. Change the column to change the board.' }),
      ).toHaveAttribute('href', companyProjectBoardByKeyPath(7, 'QA', { n: 27 }));

      await userEvent.click(screen.getByRole('combobox', { name: 'Column' }));
      const listbox = await screen.findByRole('listbox');
      expect(
        within(within(listbox).getByRole('group', { name: 'Dev' })).getByRole('option', { name: 'Backlog' }),
      ).toBeInTheDocument();
      expect(
        within(within(listbox).getByRole('group', { name: 'Not on any board' })).getByRole('option', {
          name: 'Icebox',
        }),
      ).toBeInTheDocument();
    });

    it('shows the columns the task went through on the Journey tab', async () => {
      renderAuthedPage(<TaskPage />, { props: severalBoards });

      await userEvent.click(screen.getByRole('tab', { name: 'Journey' }));

      const steps = within(await screen.findByRole('list', { name: 'Journey' })).getAllByRole('listitem');
      expect(steps.map((step) => step.textContent)).toEqual([
        expect.stringContaining('Testing'),
        expect.stringContaining('Backlog'),
      ]);
      expect(steps[0]).toHaveTextContent('Moved by Dana Scout');
    });
  });

  it('says when the task is archived', () => {
    renderAuthedPage(<TaskPage />, { props: pageProps({ archived: true }) });

    expect(screen.getByText('Archived')).toBeInTheDocument();
  });

  it('returns to the Tasks list once the task is deleted', async () => {
    const fetchSpy = answerFetch({ 'DELETE /api/v1/projects/7/tasks/3': {} });
    renderAuthedPage(<TaskPage />, { props: pageProps() });

    await userEvent.click(screen.getByRole('button', { name: 'Delete' }));
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Delete' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith('/company/projects/7/tasks'));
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
            ? new Response(JSON.stringify({ code: 'validation_failed', message: 'File is too large' }), {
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
        'POST /api/v1/projects/7/tasks/3/assets': new Response(
          JSON.stringify({ code: 'validation_failed', message: 'File is too large' }),
          {
            status: 422,
            headers: { 'Content-Type': 'application/json' },
          },
        ),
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
