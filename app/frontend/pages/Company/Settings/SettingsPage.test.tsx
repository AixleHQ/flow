import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it, vi } from 'vitest';

import { visitHeld } from 'test/inertiaVisit';
import { act, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import SettingsPage from './SettingsPage';

const company = {
  name: 'Acme Robotics',
  displayName: null,
  emailDomain: 'acme-robotics.example',
  logoUrl: null,
  primaryColor: '#4785FF',
  secondaryColor: '#bb9af7',
  autoAcceptUsers: false,
};

const capacity = {
  maxSessions: 20,
  minimum: 1,
  available: 14,
  reserved: 6,
  allocations: [{ name: 'Gateway', maxSessions: 6 }],
  projectDefault: 4,
  canManage: true,
  billed: true,
};

async function typeWorkers(value: string) {
  await userEvent.clear(screen.getByLabelText(/Workers/));
  await userEvent.type(screen.getByLabelText(/Workers/), value);
}

describe('Company settings page', () => {
  it('UC-5.1: focuses the Workers field when the add-workers prompt sent the admin here', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity, canManage: true },
      url: '/company/settings?focus=workers',
    });

    expect(screen.getByLabelText(/Workers/)).toHaveFocus();
  });

  it('reports the capacity and how the projects spent it', () => {
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    expect(screen.getByText(/6 of 20 is reserved by projects, leaving 14/)).toBeInTheDocument();
    expect(screen.getByText(/Reserved: Gateway 6/)).toBeInTheDocument();
  });

  it('speaks of guarantees where a project’s guarantee and its max are set apart', () => {
    renderAuthedPage(<SettingsPage />, {
      props: {
        company,
        capacity: {
          ...capacity,
          split: true,
          canManage: false,
          allocations: [{ name: 'Gateway', guaranteedSessions: 6, maxSessions: null }],
        },
        canManage: true,
      },
    });

    expect(screen.getByText(/6 of 20 is guaranteed to projects, leaving 14/)).toBeInTheDocument();
    expect(screen.getByText(/Guaranteed: Gateway 6/)).toBeInTheDocument();
  });

  it('says the reservations are paused when they add up to more than the company may run', () => {
    renderAuthedPage(<SettingsPage />, {
      props: {
        company,
        capacity: {
          ...capacity,
          maxSessions: 4,
          reserved: 6,
          available: 0,
          reservationsPaused: true,
          effectiveLimit: 4,
        },
        canManage: true,
      },
    });

    expect(screen.getByRole('alert')).toHaveTextContent(
      'Projects reserve 6 workers, more than the company’s 4 workers',
    );
    expect(screen.queryByText(/is reserved by projects, leaving/)).not.toBeInTheDocument();
    expect(screen.getByText(/Reserved: Gateway 6/)).toBeInTheDocument();
  });

  it('shows a self-hosted company no worker count, since nobody sells its workers', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, billed: false, projectDefault: null }, canManage: true },
    });

    expect(screen.queryByLabelText(/Workers/)).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save workers' })).not.toBeInTheDocument();
  });

  it('settles the worker count once it is saved', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30');
    await userEvent.click(screen.getByRole('button', { name: 'Save workers' }));
    const question = await screen.findByRole('dialog', { name: 'Change workers from 20 to 30?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Confirm change' }));
    await waitFor(() => expect(patch).toHaveBeenCalled());
    const options = patch.mock.calls[0][2] as { onSuccess?: () => void };
    act(() => options.onSuccess?.());

    expect(screen.getByRole('button', { name: 'Save workers' })).toBeDisabled();
  });

  it('asks a billed admin to confirm the new worker count before saving it', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30');
    await userEvent.click(screen.getByRole('button', { name: 'Save workers' }));

    const question = await screen.findByRole('dialog', { name: 'Change workers from 20 to 30?' });
    expect(within(question).getByText('The number of workers changes your bill.')).toBeInTheDocument();
    expect(patch).not.toHaveBeenCalled();

    await userEvent.click(within(question).getByRole('button', { name: 'Confirm change' }));

    await waitFor(() => expect(patch).toHaveBeenCalled());
    expect(patch.mock.calls[0][1]).toEqual({ capacity: '30' });
  });

  it('keeps the typed count unsaved when the change is cancelled', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30');
    await userEvent.click(screen.getByRole('button', { name: 'Save workers' }));
    const question = await screen.findByRole('dialog', { name: 'Change workers from 20 to 30?' });
    await userEvent.click(within(question).getByRole('button', { name: 'Cancel' }));

    await waitFor(() => expect(question).not.toBeInTheDocument());
    expect(patch).not.toHaveBeenCalled();
    expect(screen.getByLabelText(/Workers/)).toHaveValue('30');
  });

  it('never saves the worker count with the branding', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30');
    await userEvent.type(screen.getByLabelText(/Display name/), 'Acme');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    await waitFor(() => expect(patch).toHaveBeenCalled());
    expect(patch.mock.calls[0][1]).not.toHaveProperty('capacity');
  });

  it('does not save the worker count on Enter', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30{Enter}');

    expect(patch).not.toHaveBeenCalled();
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('offers no Save for a changed worker count when leaving the page', async () => {
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    await typeWorkers('30');
    let held = false;
    act(() => {
      held = visitHeld('/company/projects');
    });
    expect(held).toBe(true);

    const question = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
    expect(within(question).queryByRole('button', { name: 'Save' })).not.toBeInTheDocument();
  });

  it('shows the trial its one worker, with no number to choose', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, trialWorkers: 1, canManage: false }, canManage: true },
    });

    expect(screen.queryByLabelText(/Workers/)).not.toBeInTheDocument();
    expect(screen.getByText('1')).toBeInTheDocument();
    expect(screen.getByText(/one worker until a card is added/)).toBeInTheDocument();
    // The stored limit is not what runs, so its reservations would contradict the one.
    expect(screen.queryByText(/is reserved by projects/)).not.toBeInTheDocument();
  });

  it('tells a Marketplace admin the fewest workers the installation allows', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, minimum: 3 }, canManage: true },
    });

    expect(screen.getByText(/At least 3 in this installation/)).toBeInTheDocument();
    expect(screen.queryByText(/Leave empty for no limit/)).not.toBeInTheDocument();
  });

  // The hosted product invoices for this number, so it is shown and not offered.
  it('shows the limit read-only when it is not this admin to move', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, canManage: false }, canManage: true },
    });

    expect(screen.queryByLabelText(/Workers/)).not.toBeInTheDocument();
    expect(screen.getByText('20')).toBeInTheDocument();
    expect(screen.getByText(/contact us to change this/)).toBeInTheDocument();
  });

  // Omitting the key is what tells the server no limit was submitted at all —
  // sending an empty one would clear it.
  it('never submits a capacity it may not set', async () => {
    const patch = vi.spyOn(router, 'patch').mockImplementation(() => undefined);
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, canManage: false }, canManage: true },
    });

    await userEvent.type(screen.getByLabelText(/Display name/), 'Acme');
    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    await waitFor(() => expect(patch).toHaveBeenCalled());
    expect(patch.mock.calls[0][1]).not.toHaveProperty('capacity');
  });

  // Joining lives on the Access tab now, and must not come back here: two
  // controls for one field would fight, and this page's deferred Save would
  // send a stale copy over whatever Access had just set.
  it('leaves who may join to the Access tab', () => {
    renderAuthedPage(<SettingsPage />, { props: { company, capacity, canManage: true } });

    expect(screen.queryByRole('switch', { name: /Accept new people automatically/ })).not.toBeInTheDocument();
    expect(screen.queryByText('acme-robotics.example')).not.toBeInTheDocument();
  });

  it('hides the save button from someone who may not write', () => {
    renderAuthedPage(<SettingsPage />, {
      props: { company, capacity: { ...capacity, canManage: false }, canManage: false },
    });

    expect(screen.queryByRole('button', { name: 'Save Changes' })).not.toBeInTheDocument();
  });
});
