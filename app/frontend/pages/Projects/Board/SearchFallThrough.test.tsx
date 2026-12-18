import { describe, expect, it, vi } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { apiV1ProjectTasksPath, companyProjectBoardByKeyPath, companyProjectTaskPath } from 'shared/routes';

import { SearchFallThrough } from './SearchFallThrough';
import type { ProjectColumn } from './types';

const TASKS = `GET ${apiV1ProjectTasksPath(7)}`;
const dev = { key: 'DEV', name: 'Dev' };
const qa = { key: 'QA', name: 'QA' };

const projectColumns: ProjectColumn[] = [
  { id: 30, name: 'Testing', tasksCount: 1, boards: [qa] },
  { id: 40, name: 'Icebox', tasksCount: 1, boards: [] },
];

const renderFallThrough = (search: string, onClearSearch = vi.fn()) =>
  renderPage(
    <SearchFallThrough
      projectId={7}
      board={dev}
      search={search}
      query={new URLSearchParams({ 'q[title_or_description_cont]': search }).toString()}
      projectColumns={projectColumns}
      onClearSearch={onClearSearch}
    />,
  );

describe('SearchFallThrough', () => {
  it('lists the matches on other boards, each opening its task where its column is', async () => {
    const fetchSpy = answerFetch({
      [TASKS]: [
        buildBoardTask({ id: 1, number: 485, title: 'Fix the export', boardColumnId: 30 }),
        buildBoardTask({ id: 2, number: 12, title: 'Export someday', boardColumnId: 40 }),
      ],
    });
    renderFallThrough('export');

    expect(screen.getByText('No matches on Dev.')).toBeInTheDocument();
    expect(screen.getByText('Searching other boards…')).toBeInTheDocument();
    expect(await screen.findByText('Found on other boards:')).toBeInTheDocument();

    const onQa = screen.getByRole('link', { name: /#485/ });
    expect(onQa).toHaveTextContent('#485Fix the export· QA › Testing');
    expect(onQa).toHaveAttribute('href', companyProjectBoardByKeyPath(7, 'QA', { n: 485 }));
    const onNoBoard = screen.getByRole('link', { name: /#12/ });
    expect(onNoBoard).toHaveTextContent('· Not on any board › Icebox');
    expect(onNoBoard).toHaveAttribute('href', companyProjectTaskPath(7, 12));

    const sent = new URL(String(fetchSpy.mock.calls[0][0]), 'http://flow.test').searchParams;
    expect(sent.get('exclude_board')).toBe('DEV');
    expect(sent.get('q[title_or_description_cont]')).toBe('export');
  });

  it('says the project has no match, and clears the search on request', async () => {
    answerFetch({ [TASKS]: [] });
    const onClearSearch = vi.fn();
    renderFallThrough('nothing like it', onClearSearch);

    expect(await screen.findByText('No matches in this project.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Clear search' }));
    expect(onClearSearch).toHaveBeenCalled();
  });

  it('says a searched task number is not in the project', async () => {
    answerFetch({ [TASKS]: [] });
    renderFallThrough('#999');

    expect(await screen.findByText('No task #999 in this project.')).toBeInTheDocument();
  });

  it('offers to search again when the other boards could not be searched', async () => {
    let calls = 0;
    answerFetch({
      [TASKS]: () => (++calls === 1 ? jsonResponse({ error: 'down' }, 500) : []),
    });
    renderFallThrough('export');

    expect(await screen.findByText("Couldn't search other boards.")).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(await screen.findByText('No matches in this project.')).toBeInTheDocument();
  });
});
