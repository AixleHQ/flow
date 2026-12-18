import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildProject } from 'test/factories/project';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { companyProjectBoardByKeyPath } from 'shared/routes';

import type { MapBoard, MovesData } from './ColumnMap/types';
import ColumnMapPage from './ColumnMapPage';

const project = buildProject({ id: 7, name: 'Falcon Initiative' });

const dev = { key: 'DEV', name: 'Dev' };
const qa = { key: 'QA', name: 'QA' };

const columns = [
  buildBoardColumn({ id: 100, name: 'Backlog', position: null, tasksCount: 4, boards: [dev] }),
  buildBoardColumn({
    id: 200,
    name: 'Code review',
    position: null,
    tasksCount: 2,
    boards: [dev],
    workflowBinding: { id: 1, workflowId: 9, workflowName: 'PR review', triggerMode: 'auto', cooldownSeconds: 5 },
  }),
  buildBoardColumn({ id: 300, name: 'Ready for QA', position: null, tasksCount: 1, boards: [dev, qa] }),
  buildBoardColumn({ id: 400, name: 'Testing', position: null, tasksCount: 0, boards: [qa] }),
  buildBoardColumn({ id: 500, name: 'Icebox', position: null, tasksCount: 3, boards: [] }),
];

const boards: MapBoard[] = [
  { id: 1, ...dev, columnIds: [100, 200, 300], tasksCount: 7 },
  { id: 2, ...qa, columnIds: [300, 400], tasksCount: 1 },
];

const moves: MovesData = {
  days: 14,
  observed: [
    {
      fromColumnId: 200,
      toColumnId: 300,
      kind: 'workflow',
      workflowId: 9,
      workflowName: 'PR review',
      count: 12,
      recent: [{ number: 12, title: 'Fix the login form', actor: 'Dana Reviewer', at: '2026-12-17T10:00:00Z' }],
    },
    { fromColumnId: 100, toColumnId: 200, kind: 'people', workflowId: null, workflowName: null, count: 3, recent: [] },
    {
      fromColumnId: 400,
      toColumnId: 200,
      kind: 'automation',
      workflowId: null,
      workflowName: null,
      count: 1,
      recent: [],
    },
  ],
  planned: [{ fromColumnId: 400, toColumnId: 300, outcome: 'fail', count: 1 }],
};

const MOVES_PATH = 'GET /api/v1/projects/:id/moves';

const openMap = (props: Record<string, unknown> = {}, answer: unknown = moves) => {
  const fetchSpy = answerFetch({ [MOVES_PATH]: answer });
  renderAuthedPage(<ColumnMapPage />, {
    props: {
      project,
      columns,
      boards,
      recentBoardKeys: [],
      movesWindows: [7, 14, 30],
      movesWindow: 14,
      cableStream: 'signed-stream',
      ...props,
    },
  });
  return fetchSpy;
};

const movesListRows = () =>
  within(screen.getByRole('region', { name: 'Moves' }))
    .queryAllByRole('listitem')
    .map((item) => item.textContent);

describe('ColumnMapPage', () => {
  it('draws every column once and a matrix row per board', async () => {
    openMap();

    const nodes = within(screen.getByRole('list', { name: 'Columns' })).getAllByRole('listitem');
    expect(nodes).toHaveLength(5);
    expect(
      screen.getByRole('button', { name: /^Code review, 2 tasks, on Dev, runs PR review on entry\./ }),
    ).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Icebox, 3 tasks, not on any board' })).toBeInTheDocument();
    expect(screen.getByText('Not on any board')).toBeInTheDocument();

    const table = screen.getByRole('table', { name: 'Boards and their columns' });
    const headers = within(table).getAllByRole('rowheader');
    expect(headers).toHaveLength(2);
    expect(
      within(headers[0]).getByRole('button', { name: /^Dev \(DEV\): 1 Backlog · 2 Code review · 3 Ready for QA\./ }),
    ).toBeInTheDocument();
    expect(within(headers[1]).getByText('1 task')).toBeInTheDocument();
    expect(within(table).getByRole('button', { name: 'Testing, column 2 on QA. Open QA.' })).toHaveTextContent('2');

    await screen.findByText('1 waiting · on fail');
  });

  it('opens a node on the most recently opened board that holds it, else on its first board', async () => {
    openMap({ recentBoardKeys: ['QA', 'DEV'] });

    await userEvent.click(screen.getByRole('button', { name: /^Ready for QA,.*Open QA at this column\.$/ }));
    expect(router.visit).toHaveBeenLastCalledWith(companyProjectBoardByKeyPath(7, 'QA', { column: 300 }));

    await userEvent.click(screen.getByRole('button', { name: /^Backlog,.*Open Dev at this column\.$/ }));
    expect(router.visit).toHaveBeenLastCalledWith(companyProjectBoardByKeyPath(7, 'DEV', { column: 100 }));
    await screen.findByText('1 waiting · on fail');
  });

  it('opens the first board that holds a column when no board was opened before', async () => {
    openMap();

    await userEvent.click(screen.getByRole('button', { name: /^Ready for QA,.*Open Dev at this column\.$/ }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectBoardByKeyPath(7, 'DEV', { column: 300 }));
    await screen.findByText('1 waiting · on fail');
  });

  it('lists the moves the filter keeps when shown as a list', async () => {
    openMap();

    await userEvent.click(screen.getByRole('switch', { name: 'Show as list' }));
    await waitFor(() =>
      expect(movesListRows()).toEqual([
        'Backlog → Code review · 3 · people',
        'Code review → Ready for QA · 12 · PR review',
        'Testing → Code review · 1 · automation',
        'Testing → Ready for QA · 1 waiting · on fail · planned',
      ]),
    );

    await userEvent.click(screen.getByRole('radio', { name: 'Workflows' }));
    expect(movesListRows()).toEqual([
      'Code review → Ready for QA · 12 · PR review',
      'Testing → Ready for QA · 1 waiting · on fail · planned',
    ]);

    await userEvent.click(screen.getByRole('radio', { name: 'People' }));
    expect(movesListRows()).toEqual(['Backlog → Code review · 3 · people']);
  });

  it('shows the last moves of an arc on hover', async () => {
    openMap();

    await userEvent.hover(await screen.findByText(/· PR review/));

    const tip = await screen.findByRole('tooltip');
    expect(tip).toHaveTextContent('Code review → Ready for QA');
    expect(tip).toHaveTextContent('12 moves in the last 14 days · PR review');
    expect(tip).toHaveTextContent('#12 Fix the login form · Dana Reviewer');
  });

  it('keeps the nodes and the matrix when moves fail to load, and tries again', async () => {
    let calls = 0;
    const fetchSpy = openMap({}, () => (calls++ === 0 ? jsonResponse({ error: 'boom' }, 500) : moves));

    expect(await screen.findByRole('alert')).toHaveTextContent("Couldn't load moves.");
    expect(within(screen.getByRole('list', { name: 'Columns' })).getAllByRole('listitem')).toHaveLength(5);
    expect(screen.getAllByRole('row')).toHaveLength(2);

    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));

    expect(await screen.findByText('1 waiting · on fail')).toBeInTheDocument();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('says so when nothing moved in the window, and fetches again for another window', async () => {
    const fetchSpy = openMap({}, { days: 14, observed: [], planned: [] });

    expect(
      await screen.findByText('No moves in the last 14 days. Arrows appear as tasks move between columns.'),
    ).toBeInTheDocument();

    await userEvent.selectOptions(screen.getByRole('combobox', { name: 'Time window' }), '30');

    expect(
      await screen.findByText('No moves in the last 30 days. Arrows appear as tasks move between columns.'),
    ).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenLastCalledWith('/api/v1/projects/7/moves?days=30', expect.anything());
  });

  it('asks for a second board while the project has one', async () => {
    openMap({ boards: [boards[0]], columns: columns.slice(0, 3) });

    expect(
      screen.getByText('Add a board to split this process. Columns can sit on several boards.'),
    ).toBeInTheDocument();
    expect(screen.getAllByRole('row')).toHaveLength(1);
    await screen.findByText(/· PR review/);
  });

  it('drops the hint once the project has two boards', async () => {
    openMap();

    expect(
      screen.queryByText('Add a board to split this process. Columns can sit on several boards.'),
    ).not.toBeInTheDocument();
    await screen.findByText('1 waiting · on fail');
  });

  it('starts a new board from the header, naming the sole board first', async () => {
    openMap({ boards: [boards[0]], columns: columns.slice(0, 3) });

    await userEvent.click(screen.getByRole('button', { name: 'New board' }));

    const dialog = await screen.findByRole('dialog', { name: 'New board' });
    expect(within(dialog).getByRole('textbox', { name: 'Name the current board' })).toHaveValue('Dev');
    await screen.findByText(/· PR review/);
  });

  it('offers a viewer no new board', async () => {
    openMap({ projectPermissions: { canExecute: false, canManage: false, canManageCompany: false } });

    expect(screen.queryByRole('button', { name: 'New board' })).not.toBeInTheDocument();
    await screen.findByText('1 waiting · on fail');
  });

  it('gives writers board settings from a row, and viewers none', async () => {
    openMap();

    await userEvent.click(screen.getByRole('button', { name: 'Board settings for QA' }));
    expect(router.visit).toHaveBeenCalledWith(companyProjectBoardByKeyPath(7, 'QA', { settings: 1 }));
    await screen.findByText('1 waiting · on fail');
  });

  it('shows a viewer no board settings', async () => {
    openMap({ projectPermissions: { canExecute: false, canManage: false, canManageCompany: false } });

    expect(screen.queryByRole('button', { name: /^Board settings/ })).not.toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: 'Open board' })).toHaveLength(2);
    await screen.findByText('1 waiting · on fail');
  });

  it('keeps a board highlighted from its row label until Escape', async () => {
    openMap();

    const pin = screen.getByRole('button', { name: /^QA \(QA\):/ });
    await userEvent.click(pin);

    expect(pin).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('status')).toHaveTextContent('QA kept highlighted. Esc or click elsewhere to clear.');

    await userEvent.keyboard('{Escape}');

    expect(pin).toHaveAttribute('aria-pressed', 'false');
    expect(screen.getByRole('status')).toBeEmptyDOMElement();
    await screen.findByText('1 waiting · on fail');
  });

  it('opens a board from a dot and from its row', async () => {
    openMap();

    await userEvent.click(screen.getByRole('button', { name: 'Ready for QA, column 1 on QA. Open QA.' }));
    expect(router.visit).toHaveBeenLastCalledWith(companyProjectBoardByKeyPath(7, 'QA', { column: 300 }));

    const devRow = screen.getAllByRole('row')[0];
    await userEvent.click(within(devRow).getByRole('button', { name: 'Open board' }));
    expect(router.visit).toHaveBeenLastCalledWith(companyProjectBoardByKeyPath(7, 'DEV'));
    await screen.findByText('1 waiting · on fail');
  });
});
