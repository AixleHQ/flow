import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderAuthedPage, screen, within } from 'test/renderPage';

import WorkersPage from './WorkersPage';

const since = new Date(Date.now() - 42 * 60_000).toISOString();

const props = (overrides: Record<string, unknown> = {}) => ({
  waiting: [],
  running: [],
  workers: 4,
  projects: [
    { id: 1, name: 'SDLC', guaranteedSessions: 2, maxSessions: 3 },
    { id: 2, name: 'Marketing', guaranteedSessions: null, maxSessions: null },
  ],
  guaranteed: 2,
  guaranteesPaused: false,
  canManage: false,
  ...overrides,
});

describe('Company/Workers/WorkersPage', () => {
  it('UC-2.8: lists the waiting sessions in the order they start, hiding a project the viewer cannot open', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          { id: 11, project: null, since, position: 1, cause: 'company_full', projectMax: 4 },
          {
            id: 12,
            project: { id: 1, name: 'SDLC' },
            sessionId: 901,
            workflowName: 'Ship',
            stepName: 'Review',
            task: { number: 7, title: 'Fix login' },
            since,
            position: 2,
            cause: 'project_max',
            projectMax: 3,
          },
        ],
      }),
    });

    const rows = within(screen.getAllByRole('table')[1]).getAllByRole('row').slice(1);
    expect(within(rows[0]).getByText('1st')).toBeInTheDocument();
    expect(within(rows[0]).getByText('Another project')).toBeInTheDocument();
    expect(within(rows[0]).getByText('All 4 of your workers are busy')).toBeInTheDocument();
    expect(within(rows[1]).getByRole('link', { name: 'Ship · Review' })).toBeInTheDocument();
    expect(within(rows[1]).getByText('#7 Fix login')).toBeInTheDocument();
    expect(within(rows[1]).getByText('42 minutes')).toBeInTheDocument();
    expect(within(rows[1]).getByText('This project runs at most 3 at once')).toBeInTheDocument();
  });

  it('UC-2.10: with nothing waiting says so and shows no figure about free workers', () => {
    renderAuthedPage(<WorkersPage />, { props: props() });

    expect(screen.getByText('Nothing is waiting for a worker.')).toBeInTheDocument();
    expect(screen.getByText('No session is running.')).toBeInTheDocument();
    expect(screen.queryByText(/idle|free worker|utili/i)).not.toBeInTheDocument();
  });

  it('puts how projects get workers first, then what waits, then what runs', () => {
    renderAuthedPage(<WorkersPage />, { props: props() });

    const headings = ['How projects get workers', 'Waiting', 'Running now'].map((text) => screen.getByText(text));
    headings.slice(1).forEach((heading, index) => {
      expect(headings[index].compareDocumentPosition(heading) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });
    expect(
      screen.getByText('Changes apply to sessions that start after them. A running session keeps its worker.'),
    ).toBeInTheDocument();
  });

  it('lists how each project gets workers, with Edit only for those who may change it', () => {
    const { unmount } = renderAuthedPage(<WorkersPage />, { props: props() });

    const marketing = screen.getByRole('row', { name: /Marketing/ });
    expect(within(marketing).getByText('All (4)')).toBeInTheDocument();
    expect(screen.getByText('2 workers are guaranteed to projects, the rest shared.')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Edit' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });
    expect(screen.getAllByRole('link', { name: 'Edit' })).toHaveLength(2);
  });

  it('says the guarantees are paused while they add up to more than the workers', () => {
    renderAuthedPage(<WorkersPage />, { props: props({ workers: 1, guaranteed: 2, guaranteesPaused: true }) });

    expect(screen.getByText('Project guarantees are paused')).toBeInTheDocument();
  });
});
