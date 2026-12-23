import { DndContext } from '@dnd-kit/core';
import { SortableContext } from '@dnd-kit/sortable';
import type { ReactNode } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';
import { renderPage, screen } from 'test/renderPage';

import { CardErrorBoundary } from './CardErrorBoundary';
import { SortableTaskCard } from './SortableTaskCard';
import { TaskCardUI } from './TaskCardUI';
import type { Task } from './types';

// Tags as a string instead of an array: the payload that broke a real card in UAT (#526).
// TaskCardUI throws "map is not a function" on it.
const BROKEN_TAGS = 'boom' as unknown as string[];

const brokenTask = (overrides: Partial<Task> = {}) =>
  buildBoardTask({ id: 1, number: 41, title: 'Broken card', tags: BROKEN_TAGS, ...overrides }) as Task;

const column = (tasks: Task[], Card: (props: { task: Task }) => ReactNode = TaskCardUI) => (
  <>
    {tasks.map((t) => (
      <CardErrorBoundary key={t.id} task={t} href={`/tasks/${t.number}`}>
        <Card task={t} />
      </CardErrorBoundary>
    ))}
  </>
);

const fallbackLink = (title: string) => screen.queryByRole('link', { name: new RegExp(`^#41\\s*${title}$`) });

describe('CardErrorBoundary', () => {
  // React reports every caught render error to console.error; the error is the point of the test.
  beforeEach(() => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });
  afterEach(() => vi.restoreAllMocks());

  it('shows a card that fails to render as its number and title, and leaves the other cards alone', () => {
    const healthy = buildBoardTask({ id: 2, number: 42, title: 'Fix login' }) as Task;

    renderPage(column([brokenTask(), healthy]));

    expect(fallbackLink('Broken card')).toHaveAttribute('href', '/tasks/41');
    expect(screen.getByText('Fix login')).toBeInTheDocument();
  });

  it('retries the real card once a new task object arrives', () => {
    const broken = brokenTask();
    const { rerender } = renderPage(column([broken]));

    expect(fallbackLink('Broken card')).toBeInTheDocument();

    rerender(column([{ ...broken, title: 'Fixed title', tags: ['ok'] }]));

    expect(screen.getByText('ok')).toBeInTheDocument();
    expect(screen.getByText('Fixed title')).toBeInTheDocument();
    expect(fallbackLink('Fixed title')).not.toBeInTheDocument();
  });

  it('tries a still broken new task object once and keeps the fallback with its new title', () => {
    let attempts = 0;
    function CountingCard({ task }: { task: Task }) {
      attempts += 1;
      return <TaskCardUI task={task} />;
    }
    const broken = brokenTask();
    const { rerender } = renderPage(column([broken], CountingCard));
    const attemptsBefore = attempts;

    rerender(column([{ ...broken, title: 'Still broken' }], CountingCard));

    expect(fallbackLink('Still broken')).toBeInTheDocument();
    expect(attempts - attemptsBefore).toBeGreaterThan(0);
    expect(attempts - attemptsBefore).toBeLessThanOrEqual(attemptsBefore);
  });

  it('keeps the fallback while the same task object is re-rendered', () => {
    const broken = brokenTask();
    const { rerender } = renderPage(column([broken]));

    rerender(column([broken]));

    expect(fallbackLink('Broken card')).toBeInTheDocument();
  });

  it('brings the real card back inside the board wiring once a clean task arrives', () => {
    const board = (task: Task) => (
      <DndContext>
        <SortableContext items={[`task-${task.id}`]}>
          <SortableTaskCard task={task} href={`/tasks/${task.number}`} />
        </SortableContext>
      </DndContext>
    );
    const broken = brokenTask();
    const { rerender } = renderPage(board(broken));

    expect(fallbackLink('Broken card')).toBeInTheDocument();

    rerender(board({ ...broken, tags: ['ok'] }));

    expect(screen.getByText('ok')).toBeInTheDocument();
    expect(fallbackLink('Broken card')).not.toBeInTheDocument();
  });
});
