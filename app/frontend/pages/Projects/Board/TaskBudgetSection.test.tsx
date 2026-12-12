import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildTaskBudget, buildTaskBudgetDefault } from 'test/factories/taskBudget';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { TaskBudgetSection } from './TaskBudgetSection';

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

const render = (sectionTask = task(), canExecute = true) =>
  renderPage(<TaskBudgetSection projectId={1} task={sectionTask} canExecute={canExecute} />, { props });

const answerPatch = (calls: { taskBudget: Record<string, unknown> }[]) =>
  answerFetch({
    'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
      calls.push(JSON.parse(String(init?.body)));
      return new Response(null, { status: 204 });
    },
  });

const noLimits = {
  timeBudget: null,
  costBudget: null,
  tokensBudget: null,
  runsBudget: null,
  timeUnlimited: false,
  costUnlimited: false,
  tokensUnlimited: false,
  runsUnlimited: false,
};

describe('TaskBudgetSection', () => {
  it('shows a row per limit in effect, with absolute values and no source label', () => {
    render();

    expect(screen.getByText('Total time')).toBeInTheDocument();
    expect(screen.getByText('10m / 1h')).toBeInTheDocument();
    expect(screen.getByRole('progressbar', { name: 'Total time: 10m / 1h' })).toBeInTheDocument();
    expect(screen.queryByText(/Inherited|Overridden|Own\b/)).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Edit limits' })).toBeInTheDocument();
  });

  it('is a header with one button when no limit is in effect, and leaves out a measure with no limit', () => {
    render(task([buildTaskBudget({ timeUnlimited: true })]));

    expect(screen.getByText('Budget')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Set limits' })).toBeInTheDocument();
    expect(screen.queryByText('Total time')).not.toBeInTheDocument();
    expect(screen.queryByRole('progressbar')).not.toBeInTheDocument();
  });

  it('keeps the edit panel closed until the button is pressed', async () => {
    render();

    expect(screen.queryByTestId('task-budget-editor')).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));

    expect(screen.getByTestId('task-budget-editor')).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Time (minutes)' })).toHaveAttribute('placeholder', '60');
  });

  it('hides the limits button while the panel is open, and brings it back after Cancel', async () => {
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    expect(screen.queryByRole('button', { name: 'Edit limits' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(screen.getByRole('button', { name: 'Edit limits' })).toBeInTheDocument();
  });

  it('switches an inherited limit off for this task', async () => {
    const calls: { taskBudget: Record<string, unknown> }[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    const field = screen.getByLabelText('Time (minutes)');
    const button = screen.getByRole('button', { name: 'No limit for this task: Time (minutes)' });
    expect(field).toBeEnabled();
    expect(button).toHaveTextContent('No limit for this task');

    await userEvent.click(button);
    expect(field).toBeDisabled();
    expect(button).toHaveTextContent('Use the limit again');

    await userEvent.click(screen.getByRole('button', { name: 'Save limits' }));

    await waitFor(() =>
      expect(calls).toEqual([{ taskBudget: { ...noLimits, workflowId: null, timeUnlimited: true } }]),
    );
    expect(router.reload).toHaveBeenCalledWith({ only: ['selected_task', 'tasks'] });
  });

  it('overrides a limit with another value', async () => {
    const calls: { taskBudget: Record<string, unknown> }[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Time (minutes)' }), '30');
    await userEvent.click(screen.getByRole('button', { name: 'Save limits' }));
    await waitFor(() => expect(calls).toEqual([{ taskBudget: { ...noLimits, workflowId: null, timeBudget: 1800 } }]));
  });

  it("adds a limit of the task's own for another workflow, and sends only what changed", async () => {
    const calls: { taskBudget: Record<string, unknown> }[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    await userEvent.click(screen.getByPlaceholderText('Choose a workflow'));
    await userEvent.click(await screen.findByRole('option', { name: 'QA' }));
    await userEvent.click(screen.getAllByLabelText('Add a limit to QA')[0]);
    await userEvent.click(await screen.findByRole('option', { name: 'Runs' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Runs' }), '3');
    await userEvent.click(screen.getByRole('button', { name: 'Save limits' }));

    await waitFor(() => expect(calls).toEqual([{ taskBudget: { ...noLimits, workflowId: 7, runsBudget: 3 } }]));
  });

  it('shows only the measures in effect, and adds another from the section', async () => {
    const calls: { taskBudget: Record<string, unknown> }[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    expect(screen.getByRole('textbox', { name: 'Time (minutes)' })).toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'Runs' })).not.toBeInTheDocument();
    expect(screen.queryAllByLabelText('Add a limit to QA')).toHaveLength(0);

    await userEvent.click(screen.getAllByLabelText('Add a limit to the whole task')[0]);
    await userEvent.click(await screen.findByRole('option', { name: 'Runs' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Runs' }), '4');
    await userEvent.click(screen.getByRole('button', { name: 'Save limits' }));

    await waitFor(() => expect(calls).toEqual([{ taskBudget: { ...noLimits, workflowId: null, runsBudget: 4 } }]));
  });

  it('shows no workflow section without a limit in effect, only the whole task and the add action', async () => {
    renderPage(
      <TaskBudgetSection projectId={1} task={task([buildTaskBudget({ workflowId: 7, timeSpend: 5 })])} canExecute />,
      {
        props: { ...props, taskBudgetDefaults: [] },
      },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Set limits' }));
    expect(screen.getByText('Whole task')).toBeInTheDocument();
    expect(screen.queryAllByLabelText('Add a limit to QA')).toHaveLength(0);
    expect(screen.getByPlaceholderText('Choose a workflow')).toBeInTheDocument();
  });

  it('shows the section of a workflow with a default limit', async () => {
    renderPage(<TaskBudgetSection projectId={1} task={task([])} canExecute />, {
      props: { ...props, taskBudgetDefaults: [buildTaskBudgetDefault({ id: 2, workflowId: 7, runsBudget: 2 })] },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    expect(screen.getByText('QA')).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Runs' })).toHaveAttribute('placeholder', '2');
  });

  it('refuses an invalid limit with a message and sends nothing', async () => {
    const calls: { taskBudget: Record<string, unknown> }[] = [];
    answerPatch(calls);
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));
    const input = screen.getByRole('textbox', { name: 'Time (minutes)' });
    for (const text of ['0', '-3', 'abc', '0.001']) {
      await userEvent.clear(input);
      await userEvent.type(input, text);
      await userEvent.click(screen.getByRole('button', { name: 'Save limits' }));
      expect(await screen.findByText(/Enter a number|greater than zero|finer than a second/)).toBeInTheDocument();
    }

    expect(calls).toEqual([]);
  });

  it('shows a used-up limit', () => {
    render(task([buildTaskBudget({ timeSpend: 3600 })]));

    expect(screen.getByRole('progressbar', { name: 'Total time: 1h / 1h' })).toBeInTheDocument();
  });

  it('renders nothing with the flag off', () => {
    renderPage(<TaskBudgetSection projectId={1} task={task()} canExecute />);

    expect(screen.queryByTestId('task-budget-section')).not.toBeInTheDocument();
  });

  it('shows the limits but no button to a read-only viewer', () => {
    render(task(), false);

    expect(screen.getByText('10m / 1h')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /limits/ })).not.toBeInTheDocument();
  });

  it("does not carry one task's open panel into the next", async () => {
    const view = render();
    await userEvent.click(screen.getByRole('button', { name: 'Edit limits' }));

    view.rerender(<TaskBudgetSection projectId={1} task={task([buildTaskBudget({ timeSpend: 60 })], 3)} canExecute />);

    expect(screen.queryByTestId('task-budget-editor')).not.toBeInTheDocument();
    expect(screen.getByText('1m / 1h')).toBeInTheDocument();
  });
});
