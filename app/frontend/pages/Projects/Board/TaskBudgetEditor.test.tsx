import { describe, expect, it } from 'vitest';

import { buildBoardColumn } from 'test/factories/boardColumn';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { TaskBudgetEditor } from './TaskBudgetEditor';

const entry = (over = {}) => ({
  workflowId: null,
  workflowName: null,
  measure: 'time',
  limit: 3600,
  spent: 600,
  source: 'inherited',
  usedUp: false,
  label: 'Total time',
  amounts: '10 min of 60 min',
  ...over,
});

const render = () =>
  renderPage(<TaskBudgetEditor projectId={1} taskId={2} columns={[buildBoardColumn()]} />, {
    props: { features: { taskBudgets: true } },
  });

describe('TaskBudgetEditor', () => {
  it('shows an inherited limit and switches it off for this task', async () => {
    const calls: unknown[] = [];
    answerFetch({
      'GET /api/v1/projects/1/tasks/2/budget': { entries: [entry()] },
      'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
        calls.push(JSON.parse(String(init?.body)));
        return { entries: [entry({ limit: null, source: 'unlimited', amounts: null })] };
      },
    });
    render();

    expect(await screen.findByText('Total time: 10 min of 60 min')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'No limit' }));

    expect(await screen.findByText('Total time: no limit for this task')).toBeInTheDocument();
    expect(calls).toEqual([{ workflowId: null, measure: 'time', mode: 'unlimited' }]);
    expect(screen.getByRole('button', { name: 'Inherit' })).toBeInTheDocument();
  });

  it('overrides a limit with another value', async () => {
    const calls: unknown[] = [];
    answerFetch({
      'GET /api/v1/projects/1/tasks/2/budget': { entries: [entry()] },
      'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
        calls.push(JSON.parse(String(init?.body)));
        return { entries: [entry({ limit: 1800, source: 'overridden', amounts: '10 min of 30 min' })] };
      },
    });
    render();

    await userEvent.click(await screen.findByRole('button', { name: 'Edit Total time' }));
    const input = screen.getByRole('textbox', { name: /New Time \(minutes\)/ });
    await userEvent.clear(input);
    await userEvent.type(input, '30');
    await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));

    await waitFor(() =>
      expect(calls).toEqual([{ workflowId: null, measure: 'time', mode: 'limit', limitValue: 1800 }]),
    );
    expect(await screen.findByText('Total time: 10 min of 30 min')).toBeInTheDocument();
  });

  it('renders nothing and asks for nothing with the flag off', () => {
    renderPage(<TaskBudgetEditor projectId={1} taskId={2} columns={[]} />);

    expect(screen.queryByTestId('task-budget-editor')).not.toBeInTheDocument();
  });
});
