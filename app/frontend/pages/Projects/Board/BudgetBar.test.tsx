import { describe, expect, it } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { buildBoardTask } from 'test/factories/boardTask';
import { buildTaskBudget, buildTaskBudgetDefault } from 'test/factories/taskBudget';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { BudgetBar } from './BudgetBar';

const qa = buildBoardColumn({
  workflowBinding: { id: 1, workflowId: 7, workflowName: 'QA', triggerMode: 'auto', cooldownSeconds: 0 },
});

const props = {
  features: { taskBudgets: true },
  columns: [qa],
  taskBudgetDefaults: [
    buildTaskBudgetDefault({ workflowId: 7, timeBudget: 1800 }),
    buildTaskBudgetDefault({ id: 2, runsBudget: 5 }),
  ],
};

const task = (over = {}) =>
  buildBoardTask({
    taskBudgets: [buildTaskBudget({ workflowId: 7, timeSpend: 1500 }), buildTaskBudget({ id: 2, runsSpend: 1 })],
    ...over,
  });

describe('BudgetBar', () => {
  it('shows a bar for the entry nearest its limit', () => {
    renderPage(<BudgetBar task={task()} />, { props });

    expect(screen.getByRole('progressbar', { name: 'QA time: 25m 0s of 30m 0s' })).toBeInTheDocument();
  });

  it('lists every entry with absolute values on hover', async () => {
    renderPage(<BudgetBar task={task()} />, { props });

    await userEvent.hover(screen.getByTestId('budget-bar'));

    const popup = await screen.findByRole('tooltip');
    expect(popup).toHaveTextContent('QA time: 25m 0s of 30m 0s');
    expect(popup).toHaveTextContent('Total runs: 1 run of 5 runs');
  });

  it('says which entry is used up', () => {
    renderPage(<BudgetBar task={task({ taskBudgets: [buildTaskBudget({ workflowId: 7, timeSpend: 1800 })] })} />, {
      props,
    });

    expect(screen.getByText('Budget used up: QA time')).toBeInTheDocument();
  });

  it('renders nothing with the flag off or without a limit', () => {
    const { rerender } = renderPage(<BudgetBar task={task()} />, {
      props: { ...props, features: { taskBudgets: false } },
    });
    expect(screen.queryByTestId('budget-bar')).not.toBeInTheDocument();

    rerender(<BudgetBar task={buildBoardTask()} />);
    expect(screen.queryByTestId('budget-bar')).not.toBeInTheDocument();
  });

  it('carries its rows on the task payload', () => {
    expect(buildBoardTask().taskBudgets).toEqual([]);
  });
});
