import { describe, expect, it } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { BudgetBar } from './BudgetBar';
import type { Task } from './types';

const entry = (over: Partial<NonNullable<Task['budget']>['nearest']> = {}) => ({
  label: 'QA time',
  measure: 'time' as const,
  spent: 1500,
  limit: 1800,
  amounts: '25 min of 30 min',
  ratio: 1500 / 1800,
  source: 'inherited' as const,
  usedUp: false,
  ...over,
});

const budget = (over: Partial<NonNullable<Task['budget']>> = {}): Task['budget'] => ({
  nearest: entry(),
  usedUp: null,
  entries: [entry(), entry({ label: 'Total runs', amounts: '1 run of 5 runs', ratio: 0.2 })],
  ...over,
});

const features = { features: { taskBudgets: true } };

describe('BudgetBar', () => {
  it('shows a bar for the entry nearest its limit', () => {
    renderPage(<BudgetBar budget={budget()} />, { props: features });

    const bar = screen.getByRole('progressbar', { name: 'QA time: 25 min of 30 min' });
    expect(bar).toBeInTheDocument();
  });

  it('lists every entry with absolute values on hover', async () => {
    renderPage(<BudgetBar budget={budget()} />, { props: features });

    await userEvent.hover(screen.getByTestId('budget-bar'));

    const popup = await screen.findByRole('tooltip');
    expect(popup).toHaveTextContent('QA time: 25 min of 30 min');
    expect(popup).toHaveTextContent('Total runs: 1 run of 5 runs');
  });

  it('says which entry is used up', () => {
    const used = entry({ ratio: 1, usedUp: true, amounts: '30 min of 30 min' });
    renderPage(<BudgetBar budget={budget({ nearest: used, usedUp: { label: 'QA time', workflowName: 'QA' } })} />, {
      props: features,
    });

    expect(screen.getByText('Budget used up: QA time')).toBeInTheDocument();
  });

  it('renders nothing with the flag off or without a budget', () => {
    const { rerender } = renderPage(<BudgetBar budget={budget()} />);
    expect(screen.queryByTestId('budget-bar')).not.toBeInTheDocument();

    rerender(<BudgetBar budget={null} />);
    expect(screen.queryByTestId('budget-bar')).not.toBeInTheDocument();
  });

  it('is part of the card only through the task payload', () => {
    expect(buildBoardTask().budget).toBeNull();
  });
});
