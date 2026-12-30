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
  defaultMax: 4,
  projectWorkers: [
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
  addWorkers: null,
  overdueMinutes: 60,
  canManage: false,
  trialWorkers: null,
  ...overrides,
});

const card = (name: string) => screen.getByRole('region', { name: new RegExp(`^${name}`) });

describe('Company/Workers/WorkersPage', () => {
  it('says how many workers the company runs, and offers to change them only to an admin', () => {
    const { unmount } = renderAuthedPage(<WorkersPage />, { props: props() });

    expect(
      screen.getByText(
        'Your company runs 4 workers. Each runs one session at a time, and projects share them as set below.',
      ),
    ).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Change workers' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });
    expect(screen.getByRole('link', { name: 'Change workers' })).toHaveAttribute(
      'href',
      '/company/settings?focus=workers',
    );
  });

  it('UC-2.8: lists the waiting sessions in the order they start, with only the person of a project the viewer cannot open', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          { id: 11, project: null, person: 'Dana K.', since, position: 1, cause: 'company_full', projectMax: 4 },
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

    const waiting = card('Waiting');
    expect(within(waiting).getByRole('heading', { name: 'Waiting 2' })).toBeInTheDocument();
    expect(
      within(waiting).getByText('Next worker goes to: a person waiting → waited over 60 min → priority → longest wait'),
    ).toBeInTheDocument();
    const rows = within(waiting).getAllByRole('row').slice(1);
    expect(within(rows[0]).getByText('1')).toBeInTheDocument();
    expect(within(rows[0]).getByText('Another project')).toBeInTheDocument();
    expect(within(rows[0]).getByText('Dana K.')).toBeInTheDocument();
    expect(within(rows[0]).getByText('All 4 of your workers are busy')).toBeInTheDocument();
    expect(within(rows[1]).getByText('High')).toBeInTheDocument();
    expect(within(rows[1]).getByRole('link', { name: 'Ship › Review' })).toBeInTheDocument();
    expect(within(rows[1]).getByText('#7 Fix login')).toBeInTheDocument();
    expect(within(rows[1]).getByText('42 min')).toBeInTheDocument();
    expect(within(rows[1]).getByText('This project runs at most 3 at once')).toBeInTheDocument();
  });

  it('names the person a session waits for, and marks it as going first', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          {
            id: 11,
            project: { id: 2, name: 'Marketing' },
            sessionId: 900,
            agentSession: true,
            person: 'Dana K.',
            since,
            position: 1,
            cause: 'company_full',
            projectMax: 4,
            canMove: false,
          },
        ],
      }),
    });

    const row = within(card('Waiting')).getAllByRole('row')[1];
    expect(within(row).getByRole('link', { name: 'Agent session' })).toBeInTheDocument();
    expect(within(row).getByText('Dana K.')).toBeInTheDocument();
    expect(within(row).getByText('A person is waiting')).toBeInTheDocument();
    expect(within(row).getByText('—')).toBeInTheDocument();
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

  it('UC-5.1: suggests adding workers above everything, with what waits and for how long', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        waiting: [
          { id: 11, project: { id: 1, name: 'SDLC' }, position: 1, since, cause: 'company_full', projectMax: 4 },
        ],
        addWorkers: { kind: 'card' },
      }),
    });

    const prompt = screen.getByRole('region', { name: 'Add workers' });
    expect(prompt).toHaveTextContent(
      'All 4 of your workers are busy. 1 session is waiting, the longest for 42 minutes.',
    );
    expect(within(prompt).getByRole('link', { name: 'Add a worker' })).toBeInTheDocument();
    expect(
      prompt.compareDocumentPosition(card('How projects get workers')) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it('UC-2.10: with nothing waiting says so and shows no figure about free workers', () => {
    renderAuthedPage(<WorkersPage />, { props: props() });

    expect(within(card('Waiting')).getByText('Nothing is waiting for a worker.')).toBeInTheDocument();
    expect(screen.getByText('No session is running.')).toBeInTheDocument();
    expect(screen.queryByText(/idle worker|free worker|utili|\b\d+ of \d+\b/i)).not.toBeInTheDocument();
  });

  it('says what each busy worker is doing, and when a run had no task', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        running: [
          {
            id: 21,
            project: { id: 1, name: 'SDLC' },
            sessionId: 5,
            workflowName: 'Report',
            stepName: 'Collect',
            since,
          },
        ],
      }),
    });

    const row = within(card('Running now')).getAllByRole('row')[1];
    expect(within(row).getByRole('link', { name: 'Report › Collect' })).toBeInTheDocument();
    expect(within(row).getByText('Started by hand')).toBeInTheDocument();
    expect(within(row).getByText('42 min')).toBeInTheDocument();
  });

  describe('Suspend on a running session', () => {
    const held = {
      id: 31,
      project: null,
      person: 'Dana K.',
      since,
      mine: false,
      canSuspend: true,
      pageAgent: false,
      suspending: false,
    };
    const suspendPath = '/company/workers/running/31/suspend';

    it('asks an admin first, and says what becomes of the work', async () => {
      renderAuthedPage(<WorkersPage />, { props: props({ running: [held] }) });

      await userEvent.click(within(card('Running now')).getByRole('button', { name: 'Suspend' }));
      const dialog = await screen.findByRole('dialog', { name: 'Suspend Dana K.’s session?' });
      expect(dialog).toHaveTextContent('only they can restore it');
      expect(router.post).not.toHaveBeenCalled();

      await userEvent.click(within(dialog).getByRole('button', { name: 'Suspend' }));
      expect(router.post).toHaveBeenCalledWith(suspendPath, {}, expect.anything());
    });

    it('says a page’s agent is woken by its page', async () => {
      renderAuthedPage(<WorkersPage />, { props: props({ running: [{ ...held, pageAgent: true }] }) });

      await userEvent.click(within(card('Running now')).getByRole('button', { name: 'Suspend' }));

      const dialog = await screen.findByRole('dialog');
      expect(dialog).toHaveTextContent('the next message on the page wakes it');
      expect(dialog).not.toHaveTextContent('only they can restore it');
    });

    it('suspends one’s own session at once', async () => {
      renderAuthedPage(<WorkersPage />, { props: props({ running: [{ ...held, mine: true }] }) });

      await userEvent.click(within(card('Running now')).getByRole('button', { name: 'Suspend' }));

      expect(router.post).toHaveBeenCalledWith(suspendPath, {}, expect.anything());
    });

    it('says when its person was last active, or that they closed the terminal, once that is known', () => {
      const activeAt = new Date(Date.now() - 40 * 60_000).toISOString();
      const rows = [held, { ...held, id: 32, person: 'Joane Hill' }, { ...held, id: 33, person: 'Kim Lund' }];
      renderAuthedPage(<WorkersPage />, {
        props: props({
          running: rows,
          terminalPresence: [
            { id: 31, open: true, activeAt },
            { id: 32, open: false, activeAt: null },
          ],
        }),
      });

      expect(screen.getByRole('row', { name: /Dana K\./ })).toHaveTextContent('Active 40 min ago');
      expect(screen.getByRole('row', { name: /Joane Hill/ })).toHaveTextContent('Terminal closed');
      expect(screen.getByRole('row', { name: /Kim Lund/ })).not.toHaveTextContent(/Active|Terminal/);
    });

    it('shows a session whose files are being saved, and offers nothing for one that cannot be suspended', () => {
      renderAuthedPage(<WorkersPage />, {
        props: props({
          running: [
            { ...held, canSuspend: false, suspending: true },
            { ...held, id: 32, canSuspend: false },
          ],
        }),
      });

      expect(within(card('Running now')).getByText('Suspending…')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Suspend' })).not.toBeInTheDocument();
    });
  });

  it('puts how projects get workers first, then what waits, then what runs', () => {
    renderAuthedPage(<WorkersPage />, { props: props() });

    const cards = ['How projects get workers', 'Waiting', 'Running now'].map(card);
    cards.slice(1).forEach((later, index) => {
      expect(cards[index].compareDocumentPosition(later) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    });
    expect(
      screen.getByText('Changes apply to sessions that start after them. A running session keeps its worker.'),
    ).toBeInTheDocument();
  });

  it('lists how each project gets workers, read-only for those who may not change it', () => {
    renderAuthedPage(<WorkersPage />, { props: props() });

    const marketing = screen.getByRole('row', { name: /Marketing/ });
    expect(within(marketing).getByText('Normal')).toBeInTheDocument();
    expect(within(marketing).getByText('None')).toBeInTheDocument();
    expect(within(marketing).getByText('All')).toBeInTheDocument();
    expect(within(screen.getByRole('row', { name: /SDLC/ })).getByText('High')).toBeInTheDocument();
    expect(screen.getByText('2 workers guaranteed, the rest shared.')).toBeInTheDocument();
    expect(within(card('How projects get workers')).queryByRole('textbox')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save changes' })).not.toBeInTheDocument();
  });

  it('UC-3.9: a company admin edits several projects in place and saves them together', async () => {
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });

    const save = screen.getByRole('button', { name: 'Save changes' });
    expect(save).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Max at once for Marketing' })).toHaveAttribute('placeholder', 'All');

    await userEvent.click(screen.getByRole('combobox', { name: 'Priority for Marketing' }));
    await userEvent.click(await screen.findByRole('option', { name: 'High' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Guaranteed workers for Marketing' }), '1');
    await userEvent.clear(screen.getByRole('textbox', { name: 'Max at once for SDLC' }));
    await userEvent.click(save);

    expect(router.patch).toHaveBeenCalledWith(
      '/company/workers/projects',
      {
        projects: [
          { id: 1, priority: 'high', guaranteed: '2', max: '' },
          { id: 2, priority: 'high', guaranteed: '1', max: '' },
        ],
      },
      expect.anything(),
    );
  });

  it('shows the server’s refusal under the field it belongs to', async () => {
    vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
      options?.onError?.({ '1.guaranteed': "can't be more than the maximum of 3" });
    });
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true }) });

    await userEvent.type(screen.getByRole('textbox', { name: 'Guaranteed workers for SDLC' }), '0');
    await userEvent.click(screen.getByRole('button', { name: 'Save changes' }));

    expect(await screen.findByText("can't be more than the maximum of 3")).toBeInTheDocument();
  });

  it('during the free trial leaves only the priority to change', () => {
    renderAuthedPage(<WorkersPage />, { props: props({ canManage: true, trialWorkers: 1 }) });

    expect(screen.getByRole('textbox', { name: 'Guaranteed workers for SDLC' })).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Max at once for SDLC' })).toBeDisabled();
    expect(screen.getByText(/The free trial runs one worker/)).toBeInTheDocument();
  });

  it('without a company limit leaves only the maximum to change, says why, and what an empty one means', () => {
    const { unmount } = renderAuthedPage(<WorkersPage />, {
      props: props({ workers: null, defaultMax: 6, canManage: true }),
    });

    expect(screen.getByRole('combobox', { name: 'Priority for SDLC' })).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Guaranteed workers for SDLC' })).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Max at once for Marketing' })).toBeEnabled();
    expect(screen.getByRole('textbox', { name: 'Max at once for Marketing' })).toHaveAttribute('placeholder', '6');
    expect(
      screen.getByText(/so its projects never wait for each other: each runs up to its Max at once; empty means 6\./),
    ).toHaveTextContent('they apply once the company has a worker limit');
    expect(screen.getByText('No worker limit: every project runs up to its own Max at once.')).toBeInTheDocument();
    unmount();

    renderAuthedPage(<WorkersPage />, { props: props({ workers: null, defaultMax: 6 }) });
    expect(within(screen.getByRole('row', { name: /Marketing/ })).getByText('6')).toBeInTheDocument();
  });

  it('marks a guarantee set before guaranteed and max were separate', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({
        projectWorkers: [
          { id: 1, name: 'SDLC', priority: 'normal', guaranteedSessions: 3, maxSessions: 3, setBeforeSplit: true },
        ],
      }),
    });

    expect(screen.getByText('Set before guarantees and Max were separate')).toBeInTheDocument();
  });

  it('says the guarantees are paused while they add up to more than the workers', () => {
    renderAuthedPage(<WorkersPage />, {
      props: props({ workers: 1, guaranteed: 2, guaranteesPaused: true, canManage: true }),
    });

    const banner = screen.getByRole('status', { name: 'Guarantees paused' });
    expect(banner).toHaveTextContent('Guarantees are paused: they add up to 2, the company has 1.');
    expect(banner).toHaveTextContent('every project shares the one worker by priority');
    expect(within(banner).getByRole('link', { name: 'Change workers' })).toBeInTheDocument();
    expect(within(screen.getByRole('row', { name: /SDLC/ })).getByText('Paused')).toBeInTheDocument();
    expect(screen.getByText('2 workers guaranteed, the company has 1: guarantees are paused.')).toBeInTheDocument();
  });
});
