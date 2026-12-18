import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoard } from 'test/factories/board';
import { buildBoardColumn } from 'test/factories/boardColumn';
import { answerFetch, jsonResponse, sentBodies } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { BoardSettingsDialog } from './BoardSettingsDialog';
import type { ProjectColumn } from './types';

const REMOVE_TIP = 'Remove from this board. The column and its tasks stay.';

const columns = [
  buildBoardColumn({ id: 100, name: 'Backlog', position: 0 }),
  buildBoardColumn({ id: 200, name: 'In Progress', position: 1 }),
];

const renderDialog = (onClose = vi.fn()) =>
  renderPage(
    <BoardSettingsDialog
      opened
      onClose={onClose}
      projectId={7}
      board={{ id: 11, key: 'DEF', name: 'Default', version: 0 }}
      boards={[{ key: 'DEF', name: 'Default' }]}
      columns={columns}
    />,
  );

const settingsDialog = () => screen.getByRole('dialog', { name: 'Board settings' });

describe('BoardSettingsDialog', () => {
  it('closes untouched settings without asking', async () => {
    const onClose = vi.fn();
    renderDialog(onClose);

    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Clear' }));

    expect(onClose).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
  });

  it('asks before discarding a renamed column, and Discard closes', async () => {
    const onClose = vi.fn();
    renderDialog(onClose);

    const [backlog] = within(settingsDialog()).getAllByRole('textbox', { name: 'Column name' });
    await userEvent.type(backlog, ' later');
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Cancel' }));

    const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
    expect(onClose).not.toHaveBeenCalled();
    expect(settingsDialog()).toBeInTheDocument();

    await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('treats an added column as unsaved', async () => {
    const onClose = vi.fn();
    renderDialog(onClose);

    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Add column' }));
    await userEvent.type(within(settingsDialog()).getByRole('combobox', { name: 'Add column' }), 'Review');
    await userEvent.click(await screen.findByRole('option', { name: 'Create column "Review"' }));
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Cancel' }));

    expect(await screen.findByRole('dialog', { name: 'Discard unsaved changes?' })).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
  });

  it('saves a renamed column alone, without touching the board, and closes without asking', async () => {
    const fetchSpy = answerFetch({ 'PATCH /api/v1/projects/7/columns/:id': {} });
    const onClose = vi.fn();
    renderDialog(onClose);

    const [backlog] = within(settingsDialog()).getAllByRole('textbox', { name: 'Column name' });
    await userEvent.type(backlog, ' later');
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/columns/100')).toEqual([
      { boardColumn: { name: 'Backlog later', purpose: null } },
    ]);
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/boards/DEF')).toEqual([]);
    expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
  });

  it("links a column's workflow chip to its trigger, open in the Triggers page's form", () => {
    renderPage(
      <BoardSettingsDialog
        opened
        onClose={vi.fn()}
        projectId={7}
        board={{ id: 11, key: 'DEF', name: 'Default', version: 0 }}
        boards={[{ key: 'DEF', name: 'Default' }]}
        columns={[
          buildBoardColumn({
            id: 100,
            name: 'Backlog',
            position: 0,
            workflowBinding: { id: 42, workflowId: 3, workflowName: 'Intake', triggerMode: 'auto', cooldownSeconds: 5 },
          }),
        ]}
      />,
    );

    expect(within(settingsDialog()).getByRole('link', { name: /Intake · Auto/ })).toHaveAttribute(
      'href',
      '/company/projects/7/triggers?edit=column%3A42',
    );
  });

  it('shows no name, key or Delete board while the project has one board', () => {
    renderDialog();

    expect(within(settingsDialog()).queryByRole('textbox', { name: 'Name' })).not.toBeInTheDocument();
    expect(within(settingsDialog()).queryByRole('textbox', { name: 'Key' })).not.toBeInTheDocument();
    expect(within(settingsDialog()).queryByRole('button', { name: 'Delete board' })).not.toBeInTheDocument();
  });
});

describe('BoardSettingsDialog with several boards', () => {
  const boards = [
    { key: 'DEV', name: 'Dev' },
    { key: 'QA', name: 'QA' },
  ];
  const onDev = [{ key: 'DEV', name: 'Dev' }];
  const devColumns = [
    buildBoardColumn({ id: 100, name: 'Backlog', position: 0, boards: onDev }),
    buildBoardColumn({ id: 200, name: 'Code review', position: 1, tasksCount: 4, boards: onDev }),
    buildBoardColumn({ id: 300, name: 'Ready for QA', position: 2, boards }),
  ];
  const projectColumns: ProjectColumn[] = [
    ...devColumns.map(({ id, name, tasksCount, boards: on }) => ({ id, name, tasksCount, boards: on })),
    { id: 500, name: 'Shipped', tasksCount: 2, boards: [{ key: 'QA', name: 'QA' }] },
  ];

  const renderDev = (onClose = vi.fn()) =>
    renderPage(
      <BoardSettingsDialog
        opened
        onClose={onClose}
        projectId={7}
        board={{ id: 11, key: 'DEV', name: 'Dev', version: 4 }}
        boards={boards}
        projectColumns={projectColumns}
        columns={devColumns}
        workflows={[{ id: 9, name: 'Code check' }]}
      />,
    );

  beforeEach(() => {
    sessionStorage.clear();
    // Toasts live in one global store: a refusal shown by one test is still there in the next.
    notifications.clean();
  });

  it('marks a column the other boards share', () => {
    renderDev();

    expect(within(settingsDialog()).getByText('Also on QA')).toBeInTheDocument();
  });

  it('says what removing the last board of a column leaves behind', async () => {
    renderDev();

    const [, codeReviewRemove] = within(settingsDialog()).getAllByRole('button', { name: REMOVE_TIP });
    await userEvent.click(codeReviewRemove);

    expect(
      within(settingsDialog()).getByText('Code review will not be on any board. Its 4 tasks stay in the project.'),
    ).toBeInTheDocument();
  });

  it('warns that a new key breaks links that name the old one', async () => {
    renderDev();

    await userEvent.clear(within(settingsDialog()).getByRole('textbox', { name: 'Key' }));
    await userEvent.type(within(settingsDialog()).getByRole('textbox', { name: 'Key' }), 'ship');

    expect(within(settingsDialog()).getByRole('textbox', { name: 'Key' })).toHaveValue('SHIP');
    expect(
      within(settingsDialog()).getByText('Links and agent instructions that name DEV stop working.'),
    ).toBeInTheDocument();
  });

  it('saves the name, the column list and its order in one board update', async () => {
    const created = buildBoardColumn({ id: 900, name: 'Review', boards: onDev });
    const shipped = buildBoardColumn({ id: 500, name: 'Shipped', tasksCount: 2, boards: [{ key: 'QA', name: 'QA' }] });
    const fetchSpy = answerFetch({
      'GET /api/v1/projects/7/columns/500': shipped,
      // The server puts new columns after the ones the board already names.
      'PATCH /api/v1/projects/7/boards/DEV': buildBoard({
        key: 'DEV',
        name: 'Delivery',
        version: 5,
        boardColumns: [devColumns[0], devColumns[2], shipped, created],
      }),
      'PATCH /api/v1/projects/7/columns/reorder': {},
    });
    const onClose = vi.fn();
    renderDev(onClose);
    const dialog = settingsDialog();

    await userEvent.clear(within(dialog).getByRole('textbox', { name: 'Name' }));
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'Delivery');
    await userEvent.click(within(dialog).getAllByRole('button', { name: REMOVE_TIP })[1]);
    await userEvent.click(within(dialog).getByRole('button', { name: 'Add column' }));
    const picker = within(dialog).getByRole('combobox', { name: 'Add column' });
    await userEvent.type(picker, 'Review');
    await userEvent.click(await screen.findByRole('option', { name: 'Create column "Review"' }));
    await userEvent.type(picker, 'Ship');
    await userEvent.click(await screen.findByRole('option', { name: /^Shipped · on QA/ }));
    await within(dialog).findByDisplayValue('Shipped');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(onClose).toHaveBeenCalledTimes(1));
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/boards/DEV')).toEqual([
      {
        version: 4,
        name: 'Delivery',
        key: 'DEV',
        columnIds: [100, 300, 500],
        newColumns: [{ name: 'Review', purpose: null }],
      },
    ]);
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/columns/reorder')).toEqual([
      { board: 'DEV', columnIds: [100, 300, 900, 500] },
    ]);
    expect(router.reload).toHaveBeenCalledWith({
      only: ['board', 'boards', 'project_columns', 'columns', 'tasks', 'workflows', 'task_budget_defaults'],
    });
  });

  it('keeps what was typed when someone else changed the board first', async () => {
    answerFetch({
      'PATCH /api/v1/projects/7/boards/DEV': jsonResponse(
        { code: 'board_conflict', message: 'Dev changed since you loaded it. Reload and try again.' },
        409,
      ),
    });
    const onClose = vi.fn();
    renderDev(onClose);

    await userEvent.clear(within(settingsDialog()).getByRole('textbox', { name: 'Name' }));
    await userEvent.type(within(settingsDialog()).getByRole('textbox', { name: 'Name' }), 'Delivery');
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Dev changed since you loaded it. Reload and try again.')).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
    expect(within(settingsDialog()).getByRole('textbox', { name: 'Name' })).toHaveValue('Delivery');
  });

  it('names under the field a column name the project holds, and saves nothing while one is wrong', async () => {
    const fetchSpy = answerFetch({});
    const onClose = vi.fn();
    renderDev(onClose);
    const [backlog] = within(settingsDialog()).getAllByRole('textbox', { name: 'Column name' });

    await userEvent.clear(backlog);
    await userEvent.type(backlog, ' shipped ');
    expect(backlog).toHaveAccessibleDescription('Shipped already exists on QA. Pick another name.');

    await userEvent.clear(backlog);
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Save' }));
    expect(backlog).toHaveAccessibleDescription('Name is required.');

    await userEvent.type(backlog, 'Code Review');
    expect(backlog).toHaveAccessibleDescription('Code review already exists on Dev. Pick another name.');
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Save' }));

    expect(fetchSpy).not.toHaveBeenCalled();
    expect(onClose).not.toHaveBeenCalled();
  });

  it('saves none of the renamed columns when the board was changed elsewhere first', async () => {
    const fetchSpy = answerFetch({
      'PATCH /api/v1/projects/7/boards/DEV': jsonResponse(
        { code: 'board_conflict', message: 'Dev changed since you loaded it. Reload and try again.' },
        409,
      ),
      'PATCH /api/v1/projects/7/columns/:id': {},
    });
    renderDev();
    const dialog = settingsDialog();

    await userEvent.type(within(dialog).getAllByRole('textbox', { name: 'Column name' })[0], ' later');
    await userEvent.clear(within(dialog).getByRole('textbox', { name: 'Name' }));
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'Delivery');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Dev changed since you loaded it. Reload and try again.')).toBeInTheDocument();
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/columns/100')).toEqual([]);
    expect(within(dialog).getAllByRole('textbox', { name: 'Column name' })[0]).toHaveValue('Backlog later');
  });

  it('opens the board at its new key once the key is saved', async () => {
    answerFetch({
      'PATCH /api/v1/projects/7/boards/DEV': buildBoard({
        key: 'ENG',
        name: 'Dev',
        version: 5,
        boardColumns: devColumns,
      }),
    });
    renderDev();

    await userEvent.clear(within(settingsDialog()).getByRole('textbox', { name: 'Key' }));
    await userEvent.type(within(settingsDialog()).getByRole('textbox', { name: 'Key' }), 'ENG');
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith('/company/projects/7/board/ENG'));
  });

  it('adds a workflow to a column at once', async () => {
    const fetchSpy = answerFetch({
      'POST /api/v1/projects/7/columns/100/workflow_binding': {
        id: 31,
        workflowId: 9,
        triggerMode: 'manual',
        cooldownSeconds: 0,
        createdAt: '2026-01-01T00:00:00Z',
        updatedAt: '2026-01-01T00:00:00Z',
        workflowName: 'Code check',
      },
    });
    renderDev();

    await userEvent.click(within(settingsDialog()).getAllByRole('button', { name: 'Add workflow' })[0]);
    await userEvent.click(within(settingsDialog()).getByRole('combobox', { name: 'Workflow' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Code check' }));
    await userEvent.click(within(settingsDialog()).getByRole('radio', { name: 'Manual' }));
    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Add' }));

    expect(await within(settingsDialog()).findByText('Code check · Manual')).toBeInTheDocument();
    expect(sentBodies(fetchSpy, 'POST /api/v1/projects/7/columns/100/workflow_binding')).toEqual([
      { columnWorkflowBinding: { workflowId: 9, triggerMode: 'manual' } },
    ]);
  });

  it('deletes the board after naming the columns it leaves without one', async () => {
    sessionStorage.setItem('board-history:7', JSON.stringify(['QA']));
    const fetchSpy = answerFetch({
      'GET /api/v1/projects/7/boards/DEV': buildBoard({
        key: 'DEV',
        name: 'Dev',
        orphanedColumnNames: ['Backlog', 'Code review'],
      }),
      'DELETE /api/v1/projects/7/boards/DEV': new Response(null, { status: 204 }),
    });
    renderDev();

    await userEvent.click(within(settingsDialog()).getByRole('button', { name: 'Delete board' }));
    const confirm = await screen.findByRole('dialog', { name: 'Delete the Dev board?' });
    expect(
      await within(confirm).findByText(
        'Backlog and Code review will not be on any board. The Column map still lists them.',
      ),
    ).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Delete board' }));

    expect(await screen.findByText('Deleted Dev. Its columns and tasks are still in the project.')).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith(
      '/api/v1/projects/7/boards/DEV',
      expect.objectContaining({ method: 'DELETE' }),
    );
    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/board');
  });
});
