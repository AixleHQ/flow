import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it, vi } from 'vitest';

import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import StaffIndex, { type StaffMember } from './Index';

const buildMember = (overrides: Partial<StaffMember> = {}): StaffMember => ({
  id: 11,
  userId: 101,
  name: 'Ada Lovelace',
  email: 'ada@northwind.test',
  role: 'member',
  clientRole: 'employee',
  allClients: false,
  state: 'active',
  invitationExpired: false,
  companyIds: [],
  isSelf: false,
  ...overrides,
});

const clients = [
  { id: 1, name: 'Acme' },
  { id: 2, name: 'Globex' },
];

const render = (staff: StaffMember[], agency: Parameters<typeof buildAgencyPageProps>[0] = {}) =>
  renderPage(<StaffIndex />, { props: { ...buildAgencyPageProps(agency), staff, clients } });

describe('Agency/Staff/Index', () => {
  it('shows each person with their agency role, client role, clients and state', () => {
    render([
      buildMember({ role: 'admin', clientRole: 'admin', allClients: true, isSelf: true }),
      buildMember({ id: 12, name: 'Grace Hopper', email: 'grace@northwind.test', companyIds: [2] }),
      buildMember({ id: 13, name: 'Alan Turing', clientRole: 'viewer', state: 'invited' }),
      buildMember({ id: 14, name: 'Edsger Dijkstra', state: 'invited', invitationExpired: true }),
    ]);

    const ada = screen.getByRole('row', { name: /Ada Lovelace/ });
    expect(within(ada).getByText('You')).toBeInTheDocument();
    expect(within(ada).getByText('All clients')).toBeInTheDocument();
    expect(within(ada).getByText('Active')).toBeInTheDocument();

    const grace = screen.getByRole('row', { name: /Grace Hopper/ });
    expect(within(grace).getByText('Globex')).toBeInTheDocument();
    expect(within(grace).getByText('Member')).toBeInTheDocument();
    expect(within(grace).getByText('Employee')).toBeInTheDocument();

    const alan = screen.getByRole('row', { name: /Alan Turing/ });
    expect(within(alan).getByText('None yet')).toBeInTheDocument();
    expect(within(alan).getByText('Viewer')).toBeInTheDocument();
    expect(within(alan).getByText('Invited')).toBeInTheDocument();

    const edsger = screen.getByRole('row', { name: /Edsger Dijkstra/ });
    expect(within(edsger).getByText('Invitation expired')).toBeInTheDocument();
  });

  it('invites a person to chosen clients with the roles picked', async () => {
    render([]);

    await userEvent.click(screen.getByRole('button', { name: 'Invite' }));
    await userEvent.type(screen.getByLabelText(/^Email/), 'new@northwind.test');
    await userEvent.click(screen.getByDisplayValue('Employee'));
    await userEvent.click(await screen.findByRole('option', { name: 'Viewer' }));
    await userEvent.click(screen.getByPlaceholderText('Add clients…'));
    await userEvent.click(await screen.findByRole('option', { name: 'Globex' }));
    await userEvent.click(screen.getByRole('button', { name: 'Send invitation' }));

    await waitFor(() =>
      expect(router.post).toHaveBeenCalledWith(
        '/agency/northwind/staff',
        { email: 'new@northwind.test', role: 'member', client_role: 'viewer', all_clients: false, company_ids: [2] },
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  it('invites a person to every client, including later ones', async () => {
    render([]);

    await userEvent.click(screen.getByRole('button', { name: 'Invite' }));
    await userEvent.type(screen.getByLabelText(/^Email/), 'all@northwind.test');
    await userEvent.click(screen.getByRole('radio', { name: /All clients/ }));
    expect(screen.queryByPlaceholderText('Add clients…')).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Send invitation' }));

    await waitFor(() =>
      expect(router.post).toHaveBeenCalledWith(
        '/agency/northwind/staff',
        expect.objectContaining({ email: 'all@northwind.test', all_clients: true, company_ids: [] }),
        expect.any(Object),
      ),
    );
  });

  it('shows the reason the server refused an invitation on the field it is about', async () => {
    render([]);
    const reply = { email: 'new@northwind.test is already on the staff' };
    vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => options?.onError?.(reply));

    await userEvent.click(screen.getByRole('button', { name: 'Invite' }));
    await userEvent.type(screen.getByLabelText(/^Email/), 'new@northwind.test');
    await userEvent.click(screen.getByRole('button', { name: 'Send invitation' }));

    expect(await screen.findByText('new@northwind.test is already on the staff')).toBeInTheDocument();
  });

  it('edits a person, keeping their chosen clients', async () => {
    render([buildMember({ companyIds: [1] })]);

    await userEvent.click(screen.getByRole('button', { name: 'Actions for Ada Lovelace' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Edit' }));
    await userEvent.click(screen.getByDisplayValue('Member'));
    await userEvent.click(await screen.findByRole('option', { name: 'Admin' }));
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    await waitFor(() =>
      expect(router.patch).toHaveBeenCalledWith(
        '/agency/northwind/staff/11',
        { role: 'admin', client_role: 'employee', all_clients: false, company_ids: [1] },
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  it('resends an invitation, and removes a person once confirmed', async () => {
    render([buildMember({ state: 'invited' })]);

    await userEvent.click(screen.getByRole('button', { name: 'Resend invitation to Ada Lovelace' }));
    expect(router.post).toHaveBeenCalledWith('/agency/northwind/staff/11/resend', {}, { preserveScroll: true });

    await userEvent.click(screen.getByRole('button', { name: 'Actions for Ada Lovelace' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Remove' }));
    const dialog = await screen.findByRole('dialog', { name: 'Remove from the staff' });
    expect(router.delete).not.toHaveBeenCalled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));

    expect(router.delete).toHaveBeenCalledWith('/agency/northwind/staff/11', { preserveScroll: true });
  });

  it('offers no way to remove yourself', async () => {
    render([buildMember({ isSelf: true })]);

    await userEvent.click(screen.getByRole('button', { name: 'Actions for Ada Lovelace' }));

    expect(await screen.findByRole('menuitem', { name: 'Edit' })).toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: 'Remove' })).not.toBeInTheDocument();
  });

  it('shows a member the staff without any way to change it', () => {
    render([buildMember({ state: 'invited' })], { role: 'member', canManage: false });

    expect(screen.getByText('Ada Lovelace')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Invite' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Resend invitation/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Actions for Ada Lovelace' })).not.toBeInTheDocument();
  });
});
