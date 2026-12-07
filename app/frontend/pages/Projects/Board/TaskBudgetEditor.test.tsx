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
  renderPage(<TaskBudgetEditor projectId={1} taskId={2} columns={[buildBoardColumn()]} canExecute />, {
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
    renderPage(<TaskBudgetEditor projectId={1} taskId={2} columns={[]} canExecute />);

    expect(screen.queryByTestId('task-budget-editor')).not.toBeInTheDocument();
  });

  it('shows amounts but no controls to a read-only viewer', async () => {
    answerFetch({ 'GET /api/v1/projects/1/tasks/2/budget': { entries: [entry()] } });
    renderPage(<TaskBudgetEditor projectId={1} taskId={2} columns={[buildBoardColumn()]} canExecute={false} />, {
      props: { features: { taskBudgets: true } },
    });

    expect(await screen.findByText('Total time: 10 min of 60 min')).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
  });

  it('refuses an invalid limit with a message and sends nothing', async () => {
    const calls: unknown[] = [];
    answerFetch({
      'GET /api/v1/projects/1/tasks/2/budget': { entries: [entry()] },
      'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
        calls.push(init?.body);
        return { entries: [entry()] };
      },
    });
    render();

    await userEvent.click(await screen.findByRole('button', { name: 'Edit Total time' }));
    const input = screen.getByRole('textbox', { name: /New Time \(minutes\)/ });
    for (const text of ['0', '-3', 'abc', '0.001']) {
      await userEvent.clear(input);
      await userEvent.type(input, text);
      await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));
      expect(await screen.findByText(/Enter a number|greater than zero|finer than a second/)).toBeInTheDocument();
    }
    await userEvent.clear(input);
    await userEvent.click(screen.getByRole('button', { name: 'Save limit' }));
    expect(await screen.findByText('Enter a limit')).toBeInTheDocument();

    expect(calls).toEqual([]);
  });

  it('refuses a fractional number of runs when adding a limit', async () => {
    const calls: unknown[] = [];
    answerFetch({
      'GET /api/v1/projects/1/tasks/2/budget': { entries: [] },
      'PATCH /api/v1/projects/1/tasks/2/budget': (init?: RequestInit) => {
        calls.push(init?.body);
        return { entries: [] };
      },
    });
    render();

    await screen.findByText('No limits on this task.');
    await userEvent.type(screen.getByRole('textbox', { name: 'Limit' }), '1.5');
    await userEvent.click(screen.getByRole('button', { name: 'Add limit' }));

    expect(calls).toEqual([]);
    expect(screen.getByText(/Enter a number|finer than|greater than zero/)).toBeInTheDocument();
  });

  it('does not carry one task into the next when the next one fails to load', async () => {
    answerFetch({
      'GET /api/v1/projects/1/tasks/2/budget': { entries: [entry()] },
      'GET /api/v1/projects/1/tasks/3/budget': new Response('{}', { status: 500 }),
    });
    const view = render();
    await userEvent.click(await screen.findByRole('button', { name: 'Edit Total time' }));

    view.rerender(<TaskBudgetEditor projectId={1} taskId={3} columns={[buildBoardColumn()]} canExecute />);

    await waitFor(() => expect(screen.queryByText('Total time: 10 min of 60 min')).not.toBeInTheDocument());
    expect(screen.queryByRole('button', { name: 'Save limit' })).not.toBeInTheDocument();
  });
});
