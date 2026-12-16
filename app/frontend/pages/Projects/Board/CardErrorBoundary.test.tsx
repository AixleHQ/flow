import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';
import { renderPage, screen } from 'test/renderPage';

import { CardErrorBoundary } from './CardErrorBoundary';
import { TaskCardUI } from './TaskCardUI';
import type { Task } from './types';

const BROKEN = 'Broken card';

// Stands in for whatever part of a real card throws during render (#480).
function CardBody({ task }: { task: Task }) {
  if (task.title === BROKEN) throw new Error('card render failed');
  return <TaskCardUI task={task} />;
}

const column = (tasks: Task[]) => (
  <>
    {tasks.map((t) => (
      <CardErrorBoundary key={t.id} task={t} href={`/tasks/${t.number}`}>
        <CardBody task={t} />
      </CardErrorBoundary>
    ))}
  </>
);

describe('CardErrorBoundary', () => {
  // React reports every caught render error to console.error; the error is the point of the test.
  beforeEach(() => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });
  afterEach(() => vi.restoreAllMocks());

  it('shows a card that fails to render as its number and title, and leaves the other cards alone', () => {
    const broken = buildBoardTask({ id: 1, number: 41, title: BROKEN }) as Task;
    const healthy = buildBoardTask({ id: 2, number: 42, title: 'Fix login' }) as Task;

    renderPage(column([broken, healthy]));

    expect(screen.getByRole('link', { name: /#41\s*Broken card/ })).toHaveAttribute('href', '/tasks/41');
    expect(screen.getByText('Fix login')).toBeInTheDocument();
  });

  it('retries the real card once a new task object arrives', () => {
    const broken = buildBoardTask({ id: 1, number: 41, title: BROKEN }) as Task;
    const { rerender } = renderPage(column([broken]));

    expect(screen.getByText(BROKEN)).toBeInTheDocument();

    rerender(column([{ ...broken, title: 'Fixed title' }]));

    expect(screen.getByText('Fixed title')).toBeInTheDocument();
  });

  it('keeps the fallback while the same task object is re-rendered', () => {
    const broken = buildBoardTask({ id: 1, number: 41, title: BROKEN }) as Task;
    const { rerender } = renderPage(column([broken]));

    rerender(column([broken]));

    expect(screen.getByRole('link', { name: /#41\s*Broken card/ })).toBeInTheDocument();
  });
});
