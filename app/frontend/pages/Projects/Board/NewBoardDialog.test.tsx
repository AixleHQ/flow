import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoard } from 'test/factories/board';
import { buildBoardColumn } from 'test/factories/boardColumn';
import { answerFetch, jsonResponse, sentBodies } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { NewBoardDialog } from './NewBoardDialog';
import type { ProjectColumn } from './types';

const projectColumns: ProjectColumn[] = [
  { id: 100, name: 'Backlog', tasksCount: 3, boards: [{ key: 'DEF', name: 'Default' }] },
  { id: 200, name: 'Archive shelf', tasksCount: 0, boards: [] },
];

const dialog = () => screen.getByRole('dialog', { name: 'New board' });
const field = (name: string) => within(dialog()).getByRole('textbox', { name });

const addColumn = async (typed: string, option: string | RegExp) => {
  await userEvent.type(within(dialog()).getByRole('combobox', { name: 'Columns' }), typed);
  await userEvent.click(await screen.findByRole('option', { name: option }));
};

describe('NewBoardDialog', () => {
  beforeEach(() => sessionStorage.clear());

  const renderBesideTwo = () =>
    renderPage(
      <NewBoardDialog
        opened
        onClose={vi.fn()}
        projectId={7}
        boards={[
          { key: 'DEV', name: 'Dev' },
          { key: 'QA', name: 'QA' },
        ]}
        soleBoard={null}
        currentKey="DEV"
        projectColumns={projectColumns}
      />,
    );

  it('derives the key from the name until the key is edited', async () => {
    renderBesideTwo();

    await userEvent.type(field('Name'), 'Design');
    expect(field('Key')).toHaveValue('DES');

    await userEvent.clear(field('Key'));
    await userEvent.type(field('Key'), 'dsn');
    await userEvent.type(field('Name'), ' team');
    expect(field('Key')).toHaveValue('DSN');
  });

  it('offers Create board only once it has a name, a free key and a column', async () => {
    renderBesideTwo();
    const create = within(dialog()).getByRole('button', { name: 'Create board' });

    expect(create).toBeDisabled();
    await userEvent.type(field('Name'), 'QA');
    expect(within(dialog()).getByText('QA already exists. Pick another name.')).toBeInTheDocument();
    expect(within(dialog()).getByRole('alert')).toHaveTextContent('Add at least one column.');

    await userEvent.clear(field('Name'));
    await userEvent.type(field('Name'), 'Ops');
    await addColumn('Backlog', /^Backlog · on Default/);

    expect(within(dialog()).getByText('New tasks from the board start here')).toBeInTheDocument();
    expect(create).toBeEnabled();
  });

  it('shows a refusal from the server under the field it names', async () => {
    answerFetch({
      'POST /api/v1/projects/7/boards': jsonResponse(
        { code: 'name_taken', message: 'Ops already exists. Pick another name.' },
        422,
      ),
    });
    renderBesideTwo();

    await userEvent.type(field('Name'), 'Ops');
    await addColumn('Backlog', /^Backlog · on Default/);
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Create board' }));

    expect(await within(dialog()).findByText('Ops already exists. Pick another name.')).toBeInTheDocument();
    expect(router.visit).not.toHaveBeenCalled();
  });

  it('suggests a board-named column when the typed name is taken', async () => {
    renderBesideTwo();

    await userEvent.type(field('Name'), 'Ops');
    await userEvent.type(within(dialog()).getByRole('combobox', { name: 'Columns' }), 'backlog');

    expect(await screen.findByRole('option', { name: 'Create column "Ops backlog"' })).toBeInTheDocument();
  });

  it('names the only board, then creates the second and opens it', async () => {
    const fetchSpy = answerFetch({
      'PATCH /api/v1/projects/7/boards/DEF': buildBoard({ key: 'DEV', name: 'Dev', version: 4 }),
      'POST /api/v1/projects/7/boards': jsonResponse(
        buildBoard({
          id: 12,
          key: 'QA',
          name: 'QA',
          boardColumns: [
            buildBoardColumn({ id: 100, name: 'Backlog' }),
            buildBoardColumn({ id: 300, name: 'Testing' }),
          ],
        }),
        201,
      ),
    });
    const onClose = vi.fn();
    renderPage(
      <NewBoardDialog
        opened
        onClose={onClose}
        projectId={7}
        boards={[{ key: 'DEF', name: 'Default' }]}
        soleBoard={{ key: 'DEF', name: 'Default', version: 3 }}
        currentKey="DEF"
        projectColumns={projectColumns}
      />,
    );

    expect(field('Name the current board')).toHaveValue('Default');
    expect(within(dialog()).getByText('Both names show in the board switcher from now on.')).toBeInTheDocument();

    await userEvent.clear(field('Name the current board'));
    await userEvent.type(field('Name the current board'), 'Dev');
    await userEvent.type(field('Name'), 'QA');
    await addColumn('Backlog', /^Backlog · on Dev/);
    await addColumn('Testing', 'Create column "Testing"');
    await userEvent.click(within(dialog()).getByRole('button', { name: 'Create board' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith('/company/projects/7/board/QA'));
    expect(fetchSpy.mock.calls.map(([url, init]) => `${init?.method} ${String(url)}`)).toEqual([
      'PATCH /api/v1/projects/7/boards/DEF',
      'POST /api/v1/projects/7/boards',
    ]);
    expect(sentBodies(fetchSpy, 'PATCH /api/v1/projects/7/boards/DEF')).toEqual([
      { version: 3, name: 'Dev', key: 'DEV' },
    ]);
    expect(sentBodies(fetchSpy, 'POST /api/v1/projects/7/boards')).toEqual([
      { name: 'QA', key: 'QA', columnIds: [100], newColumns: [{ name: 'Testing' }] },
    ]);
    expect(await screen.findByText('Created QA.')).toBeInTheDocument();
    expect(onClose).toHaveBeenCalled();
    expect(sessionStorage.getItem('board-history:7')).toBe(JSON.stringify(['DEV']));
  });
});
