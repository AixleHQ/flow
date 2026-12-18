import { describe, expect, it } from 'vitest';

import { renderPage, screen, within } from 'test/renderPage';

import { formatUiDay } from 'shared/lib/formatDate';
import { companyProjectWorkflowRunPath } from 'shared/routes';

import { TaskJourney } from './TaskJourney';
import type { JourneyStep } from './types';

const steps: JourneyStep[] = [
  {
    column: { id: 3, name: 'Testing', boards: [{ key: 'QA', name: 'QA' }] },
    at: '2026-12-17T10:00:00Z',
    created: false,
    actorType: 'agent',
    actorName: 'Release bot',
    workflowRun: { id: 31, workflowName: 'PR review' },
  },
  {
    column: null,
    at: '2026-12-12T09:00:00Z',
    created: false,
    actorType: 'human',
    actorName: 'Dana Scout',
    workflowRun: null,
  },
  {
    column: { id: 1, name: 'Ready for dev', boards: [] },
    at: '2026-12-10T08:00:00Z',
    created: true,
    actorType: null,
    actorName: null,
    workflowRun: null,
  },
];

const renderJourney = (showBoards = true) =>
  renderPage(<TaskJourney projectId={7} steps={steps} showBoards={showBoards} />);

describe('TaskJourney', () => {
  it('lists every column step newest on top, the newest marked, down to the creation column', () => {
    renderJourney();

    const items = within(screen.getByRole('list', { name: 'Journey' })).getAllByRole('listitem');
    expect(items).toHaveLength(3);
    expect(items[0]).toHaveTextContent('Testing');
    expect(items[0]).toHaveAttribute('aria-current', 'step');
    expect(items[0]).toHaveTextContent(formatUiDay('2026-12-17T10:00:00Z'));
    expect(items[1]).toHaveTextContent('Deleted column');
    expect(items[1]).not.toHaveAttribute('aria-current');
    expect(items[2]).toHaveTextContent('Ready for dev');
  });

  it('names who moved the task: the run, linked, or the person', () => {
    renderJourney();

    const [moved, movedByPerson, created] = within(screen.getByRole('list', { name: 'Journey' })).getAllByRole(
      'listitem',
    );
    expect(within(moved).getByRole('link', { name: 'PR review' })).toHaveAttribute(
      'href',
      companyProjectWorkflowRunPath(7, 31),
    );
    expect(moved).toHaveTextContent('Moved by PR review');
    expect(movedByPerson).toHaveTextContent('Moved by Dana Scout');
    expect(created).not.toHaveTextContent('Moved by');
  });

  it('shows the boards of each column only while the project has several', () => {
    const { unmount } = renderJourney(true);
    const items = within(screen.getByRole('list', { name: 'Journey' })).getAllByRole('listitem');
    expect(within(items[0]).getByText('QA')).toBeInTheDocument();
    expect(within(items[2]).getByText('Not on any board')).toBeInTheDocument();
    unmount();

    renderJourney(false);
    expect(screen.queryByText('QA')).not.toBeInTheDocument();
    expect(screen.queryByText('Not on any board')).not.toBeInTheDocument();
  });
});
