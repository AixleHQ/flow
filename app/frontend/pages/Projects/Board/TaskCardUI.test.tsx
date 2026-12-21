import { describe, expect, it } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { normalizeTask } from './normalizeTask';
import { TaskCardUI } from './TaskCardUI';
import type { Task } from './types';

const renderCard = (title: string) => renderPage(<TaskCardUI task={buildBoardTask({ title }) as Task} />);

describe('TaskCardUI title', () => {
  it('cuts a long title to 300 characters plus an ellipsis and shows the full title in a padded tooltip on hover', async () => {
    const title = 'a'.repeat(400);
    renderCard(title);

    await userEvent.hover(screen.getByText(`${'a'.repeat(300)}…`));

    const tooltip = await screen.findByRole('tooltip');
    expect(tooltip).toHaveTextContent(title);
    expect(tooltip).toHaveStyle({ padding: '8px 12px' });
  });

  it('shows a short title as is, without a tooltip', async () => {
    renderCard('Fix login');

    await userEvent.hover(screen.getByText('Fix login'));

    expect(screen.queryByRole('tooltip')).not.toBeInTheDocument();
  });
});

describe('TaskCardUI queued run', () => {
  it('UC-2.7: says why the run waits for a worker and where it stands', () => {
    const task = buildBoardTask({
      title: 'Fix login',
      recentWorkflowRuns: [
        {
          id: 5,
          state: 'queued',
          createdAt: '2026-12-04T10:00:00Z',
          wait: { cause: 'project_max', position: 3, workers: 4, projectMax: 2 },
        },
      ],
    }) as Task;

    renderPage(<TaskCardUI task={task} />);

    expect(screen.getByText('Queued · 3rd in line')).toBeInTheDocument();
    expect(screen.getByText('This project runs at most 2 at once')).toBeInTheDocument();
  });
});

describe('TaskCardUI tags', () => {
  it('shows tags that arrived as a string as one tag instead of the error fallback', () => {
    const task = normalizeTask(buildBoardTask({ title: 'Fix login', tags: 'legacy-tag' as never }));

    renderPage(<TaskCardUI task={task} />);

    expect(screen.getByText('legacy-tag')).toBeInTheDocument();
    expect(screen.getByText('Fix login')).toBeInTheDocument();
  });
});
