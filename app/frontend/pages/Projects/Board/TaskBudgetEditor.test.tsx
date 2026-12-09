import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildTaskBudget, buildTaskBudgetDefault } from 'test/factories/taskBudget';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { TaskBudgetEditor } from './TaskBudgetEditor';

const props = {
  features: { taskBudgets: true },
  columns: [
    buildBoardColumn({
      workflowBinding: { id: 1, workflowId: 7, workflowName: 'QA', triggerMode: 'auto', cooldownSeconds: 0 },
    }),
  ],
  taskBudgetDefaults: [buildTaskBudgetDefault({ timeBudget: 3600 })],
};

const task = (taskBudgets = [buildTaskBudget({ timeSpend: 600 })], id = 2) => ({ id, taskBudgets });

const render = (editorTask = task(), canExecute = true) =>
  renderPage(<TaskBudgetEditor projectId={1} task={editorTask} canExecute={canExecute} />, { props });

const answerPatch = (calls: unknown[]) =>
  answerFetch({
    'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
      calls.push(JSON.parse(String(init?.body)));
      return buildTaskBudget();
    },
  });

describe('TaskBudgetEditor', () => {
  it('shows an inherited limit with its spend as absolute values', () => {
    render();

    expect(screen.getByText('Total time: 10m 0s of 1h 0m')).toBeInTheDocument();
    expect(screen.getByText('Inherited')).toBeInTheDocument();
  });

  it('switches an inherited limit off for this task', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit Total time' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'No limit for this task' }));
    await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));

    await waitFor(() => expect(calls).toEqual([{ workflowId: null, timeBudget: null, timeUnlimited: true }]));
    expect(router.reload).toHaveBeenCalledWith({ only: ['selected_task', 'tasks'] });
  });

  it('overrides a limit with another value', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit Total time' }));
    await userEvent.type(screen.getByRole('textbox', { name: /New Time \(minutes\)/ }), '30');
    await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));

    await waitFor(() => expect(calls).toEqual([{ workflowId: null, timeBudget: 1800, timeUnlimited: false }]));
  });

  it('saves a blank limit as null, so the default applies', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render(task([buildTaskBudget({ timeBudget: 600 })]));

    await userEvent.click(screen.getByRole('button', { name: 'Edit Total time' }));
    await userEvent.clear(screen.getByRole('textbox', { name: /New Time \(minutes\)/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));

    await waitFor(() => expect(calls).toEqual([{ workflowId: null, timeBudget: null, timeUnlimited: false }]));
  });

  it('adds a limit of the task\'s own for a workflow', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render(task([]));

    await userEvent.click(screen.getByRole('textbox', { name: 'Limit' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Limit' }), '3');
    await userEvent.click(screen.getByRole('button', { name: 'Add limit' }));

    await waitFor(() => expect(calls).toEqual([{ workflowId: null, timeBudget: 180, timeUnlimited: false }]));
  });

  it('renders nothing and asks for nothing with the flag off', () => {
    renderPage(<TaskBudgetEditor projectId={1} task={task()} canExecute />);

    expect(screen.queryByTestId('task-budget-editor')).not.toBeInTheDocument();
  });

  it('shows amounts but no controls to a read-only viewer', () => {
    render(task(), false);

    expect(screen.getByText('Total time: 10m 0s of 1h 0m')).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
  });

  it('refuses an invalid limit with a message and sends nothing', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit Total time' }));
    const input = screen.getByRole('textbox', { name: /New Time \(minutes\)/ });
    for (const text of ['0', '-3', 'abc', '0.001']) {
      await userEvent.clear(input);
      await userEvent.type(input, text);
      await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));
      expect(await screen.findByText(/Enter a number|greater than zero|finer than a second/)).toBeInTheDocument();
    }

    expect(calls).toEqual([]);
  });

  it('keeps Add limit off while the field is blank, and refuses a limit finer than a second', async () => {
    const calls: unknown[] = [];
    answerPatch(calls);
    render(task([]));

    expect(screen.getByRole('button', { name: 'Add limit' })).toBeDisabled();
    await userEvent.type(screen.getByRole('textbox', { name: 'Limit' }), '0.001');
    await userEvent.click(screen.getByRole('button', { name: 'Add limit' }));

    expect(calls).toEqual([]);
    expect(screen.getByText(/Enter a number|finer than|greater than zero/)).toBeInTheDocument();
  });

  it('does not carry one task\'s open edit into the next', async () => {
    const view = render();
    await userEvent.click(screen.getByRole('button', { name: 'Edit Total time' }));

    view.rerender(<TaskBudgetEditor projectId={1} task={task([buildTaskBudget({ timeSpend: 60 })], 3)} canExecute />);

    expect(screen.queryByRole('button', { name: 'Save limit' })).not.toBeInTheDocument();
    expect(screen.getByText('Total time: 1m 0s of 1h 0m')).toBeInTheDocument();
  });
});
