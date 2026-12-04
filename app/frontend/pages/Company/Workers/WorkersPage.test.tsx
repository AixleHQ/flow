import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it, vi } from 'vitest';

import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import WorkersPage from './WorkersPage';

const since = new Date(Date.now() - 42 * 60_000).toISOString();

const props = (overrides: Record<string, unknown> = {}) => ({
  waiting: [],
  running: [],
  workers: 4,
  projects: [
    { id: 1, name: 'SDLC', priority: 'high', guaranteedSessions: 2, maxSessions: 3, setBeforeSplit: false },
    {
      id: 2,
      name: 'Marketing',
      priority: 'normal',
      guaranteedSessions: null,
      maxSessions: null,
      setBeforeSplit: false,
    },
  ],
  guaranteed: 2,
  guaranteesPaused: false,
  canManage: false,
  trialWorkers: null,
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

  it('UC-4.6: moves a waiting session to the top of its project’s queue for those who may', async () => {
    const row = { since, cause: 'company_full', projectMax: 4 };
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          { ...row, id: 11, project: { id: 1, name: 'SDLC' }, position: 1, canMove: false },
          { ...row, id: 12, project: { id: 1, name: 'SDLC' }, position: 2, canMove: true },
        ],
      }),
    });

    expect(screen.getAllByRole('button', { name: 'Move to top' })).toHaveLength(1);
    await userEvent.click(screen.getByRole('button', { name: 'Move to top' }));

    expect(router.post).toHaveBeenCalledWith('/company/workers/waiting/12/move_to_top', {}, expect.anything());
  });

  it('UC-5.1: suggests adding workers above what waits when the server says so', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          { id: 11, project: { id: 1, name: 'SDLC' }, position: 1, since, cause: 'company_full', projectMax: 4 },
        ],
        addWorkers: { kind: 'trial' },
      }),
    });

    expect(screen.getByRole('link', { name: 'Add a card' })).toBeInTheDocument();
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
    expect(within(marketing).getByText('Normal')).toBeInTheDocument();
    expect(within(marketing).getByText('All (4)')).toBeInTheDocument();
    expect(within(screen.getByRole('row', { name: /SDLC/ })).getByText('High')).toBeInTheDocument();
    expect(screen.getByText('2 workers are guaranteed to projects, the rest shared.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });
    expect(screen.getAllByRole('button', { name: 'Edit' })).toHaveLength(2);
  });

  it('UC-3.9: a company admin sets a project’s priority, guarantee and maximum in one save', async () => {
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });

    await userEvent.click(within(screen.getByRole('row', { name: /Marketing/ })).getByRole('button', { name: 'Edit' }));
    const dialog = await screen.findByRole('dialog', { name: 'How Marketing gets workers' });
    expect(within(dialog).getByLabelText('Max at once')).toHaveAttribute('placeholder', 'All (4)');

    await userEvent.click(within(dialog).getByRole('combobox', { name: 'Priority' }));
    await userEvent.click(await screen.findByRole('option', { name: 'High' }));
    await userEvent.type(within(dialog).getByLabelText('Guaranteed workers'), '1');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/workers/projects/2',
      { workerSettings: { priority: 'high', guaranteed: '1', max: '' } },
      expect.anything(),
    );
  });

  it('shows the server’s refusal under the field it belongs to', async () => {
    vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
      options?.onError?.({ guaranteed: "can't be more than the maximum of 3" });
    });
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });

    await userEvent.click(within(screen.getByRole('row', { name: /SDLC/ })).getByRole('button', { name: 'Edit' }));
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Save' }));

    expect(await screen.findByText("can't be more than the maximum of 3")).toBeInTheDocument();
  });

  it('during the free trial offers only the priority', async () => {
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true, trialWorkers: 1 }) });

    await userEvent.click(within(screen.getByRole('row', { name: /SDLC/ })).getByRole('button', { name: 'Edit' }));
    const dialog = await screen.findByRole('dialog');

    expect(within(dialog).queryByLabelText('Guaranteed workers')).not.toBeInTheDocument();
    expect(within(dialog).getByText(/The free trial runs one worker/)).toBeInTheDocument();
  });

  it('marks a guarantee set before guaranteed and max were separate', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        projects: [
          { id: 1, name: 'SDLC', priority: 'normal', guaranteedSessions: 3, maxSessions: 3, setBeforeSplit: true },
        ],
      }),
    });

    expect(screen.getByText('set before guaranteed and max were separate')).toBeInTheDocument();
  });

  it('says the guarantees are paused while they add up to more than the workers', () => {
    renderAuthedPage(<WorkersPage />, { props: props({ workers: 1, guaranteed: 2, guaranteesPaused: true }) });

    expect(screen.getByText('Project guarantees are paused')).toBeInTheDocument();
  });
});
