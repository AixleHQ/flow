import { describe, expect, it } from 'vitest';

import { buildBoardActivity } from 'test/factories/boardActivity';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { apiV1ProjectActivitiesPath } from 'shared/routes';

import { ActivityFeedPanel } from './ActivityFeedPanel';

const firstPage = Array.from({ length: 20 }, (_, i) =>
  buildBoardActivity({ id: i + 1, description: `Dana Scout moved #${i + 1}` }),
);

describe('ActivityFeedPanel', () => {
  it('loads the next page of the open board’s activity', async () => {
    const fetchSpy = answerFetch({
      [`GET ${apiV1ProjectActivitiesPath(7)}`]: [buildBoardActivity({ id: 99, description: 'Dana Scout moved #99' })],
    });
    renderPage(
      <ActivityFeedPanel projectId={7} boardKey="QA" initialActivities={firstPage} opened onClose={() => {}} />,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Load more' }));

    expect(await screen.findByText('moved #99')).toBeInTheDocument();
    const sent = new URL(String(fetchSpy.mock.calls[0][0]), 'http://flow.test').searchParams;
    expect(sent.get('board')).toBe('QA');
    expect(sent.get('page')).toBe('2');
  });
});
