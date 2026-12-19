import { describe, expect, it } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import { companyProjectBoardByKeyPath } from 'shared/routes';

import { TaskBoardsLine } from './TaskBoardsLine';

const TIP = 'From its column. Change the column to change the board.';

describe('TaskBoardsLine', () => {
  it('links each board that holds the column to that board, open on the task', () => {
    renderPage(
      <TaskBoardsLine
        projectId={7}
        taskNumber={485}
        boards={[
          { key: 'DEV', name: 'Dev' },
          { key: 'QA', name: 'QA' },
        ]}
      />,
    );

    expect(screen.getByRole('link', { name: `Dev. ${TIP}` })).toHaveAttribute(
      'href',
      companyProjectBoardByKeyPath(7, 'DEV', { n: 485 }),
    );
    expect(screen.getByRole('link', { name: `QA. ${TIP}` })).toHaveAttribute(
      'href',
      companyProjectBoardByKeyPath(7, 'QA', { n: 485 }),
    );
  });

  it('says so when the column is on no board', () => {
    renderPage(<TaskBoardsLine projectId={7} taskNumber={485} boards={[]} />);

    expect(screen.getByText('Not on any board')).toBeInTheDocument();
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
  });
});
