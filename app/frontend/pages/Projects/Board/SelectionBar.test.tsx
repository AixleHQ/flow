import { describe, expect, it, vi } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { SelectionBar } from './SelectionBar';

const renderBar = (onBulkTag = vi.fn(), onBulkAssign = vi.fn()) =>
  renderPage(
    <SelectionBar
      active
      selectedCount={2}
      selectedIds={new Set([1, 2])}
      columns={[buildBoardColumn()]}
      members={[{ id: 1, name: 'Dana Scout' }]}
      teams={[{ id: 7, name: 'Planner' }]}
      canExecute
      onAction={vi.fn()}
      onBulkPriority={vi.fn()}
      onBulkAssign={onBulkAssign}
      onBulkTag={onBulkTag}
      onClear={vi.fn()}
    />,
  );

const openTagPrompt = async () => {
  await userEvent.click(screen.getByRole('button', { name: 'Add tag' }));
  return screen.findByRole('dialog', { name: 'Add tag' });
};

describe('SelectionBar Add tag prompt', () => {
  it('adds the typed tag to the selection and closes without asking', async () => {
    const onBulkTag = vi.fn();
    renderBar(onBulkTag);

    const prompt = await openTagPrompt();
    await userEvent.type(within(prompt).getByRole('textbox', { name: 'Tag name' }), '  needs-review ');
    await userEvent.click(within(prompt).getByRole('button', { name: 'Add tag' }));

    expect(onBulkTag).toHaveBeenCalledWith('needs-review');
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Add tag' })).not.toBeInTheDocument());
    expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
  });

  it('adds the tag on Enter', async () => {
    const onBulkTag = vi.fn();
    renderBar(onBulkTag);

    const prompt = await openTagPrompt();
    await userEvent.type(within(prompt).getByRole('textbox', { name: 'Tag name' }), 'blocked{Enter}');

    expect(onBulkTag).toHaveBeenCalledWith('blocked');
  });

  it('asks before discarding a typed tag, and Discard closes the prompt', async () => {
    const onBulkTag = vi.fn();
    renderBar(onBulkTag);

    const prompt = await openTagPrompt();
    await userEvent.type(within(prompt).getByRole('textbox', { name: 'Tag name' }), 'needs-review');
    await userEvent.click(within(prompt).getByRole('button', { name: 'Cancel' }));

    const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
    expect(screen.getByRole('dialog', { name: 'Add tag' })).toBeInTheDocument();

    await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Add tag' })).not.toBeInTheDocument());
    expect(onBulkTag).not.toHaveBeenCalled();

    const reopened = await openTagPrompt();
    expect(within(reopened).getByRole('textbox', { name: 'Tag name' })).toHaveValue('');
  });

  it('closes an empty prompt on Escape without asking', async () => {
    renderBar();

    await openTagPrompt();
    await userEvent.keyboard('{Escape}');

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Add tag' })).not.toBeInTheDocument());
    expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
  });
});

describe('SelectionBar Assign menu', () => {
  it('assigns the selection to a person or to a team', async () => {
    const onBulkAssign = vi.fn();
    renderBar(vi.fn(), onBulkAssign);

    await userEvent.click(screen.getByRole('button', { name: 'Assign' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Planner' }));
    expect(onBulkAssign).toHaveBeenCalledWith({ kind: 'team', id: 7 });

    await userEvent.click(screen.getByRole('button', { name: 'Assign' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: /Dana Scout/ }));
    expect(onBulkAssign).toHaveBeenCalledWith({ kind: 'user', id: 1 });
  });
});

describe('SelectionBar Move to', () => {
  it('groups the columns by board and warns when the chosen one starts runs', async () => {
    const onAction = vi.fn();
    renderPage(
      <SelectionBar
        active
        selectedCount={2}
        selectedIds={new Set([1, 2])}
        columns={[buildBoardColumn({ id: 10, name: 'Code review' })]}
        columnGroups={[
          { label: 'Dev', columns: [{ id: 10, name: 'Code review' }] },
          { label: 'QA', columns: [{ id: 30, name: 'Testing', workflowBinding: { triggerMode: 'auto' } }] },
          { label: 'Not on any board', columns: [{ id: 40, name: 'Icebox' }] },
        ]}
        members={[]}
        teams={[]}
        canExecute
        onAction={onAction}
        onBulkPriority={vi.fn()}
        onBulkAssign={vi.fn()}
        onBulkTag={vi.fn()}
        onClear={vi.fn()}
      />,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Move to' }));
    const menu = await screen.findByRole('menu');
    expect(within(menu).getByText('QA')).toBeInTheDocument();
    expect(within(menu).getByText('Not on any board')).toBeInTheDocument();
    expect(
      within(menu)
        .getAllByRole('menuitem')
        .map((item) => item.textContent),
    ).toEqual(['Code review', 'TestingRuns', 'Icebox']);

    await userEvent.click(within(menu).getByRole('menuitem', { name: /Testing/ }));
    const confirm = await screen.findByRole('dialog', { name: 'Move to column' });
    expect(within(confirm).getByText('This will start 2 agent runs.')).toBeInTheDocument();
    await userEvent.click(within(confirm).getByRole('button', { name: 'Move' }));
    expect(onAction).toHaveBeenCalledWith('move_to_column', 30);
  });
});
