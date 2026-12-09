import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it, vi } from 'vitest';

import { buildAgencyClient, buildAgencyClientRequest } from 'test/factories/agencyClients';
import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import AgencyClientsIndex from './Index';
import type { AgencyClient, AgencyClientRequest } from './types';

const render = ({
  clients = [buildAgencyClient()],
  requests = [buildAgencyClientRequest()],
  canManage = true,
}: { clients?: AgencyClient[]; requests?: AgencyClientRequest[]; canManage?: boolean } = {}) =>
  renderPage(<AgencyClientsIndex clients={clients} requests={requests} />, {
    props: { ...buildAgencyPageProps({ canManage, role: canManage ? 'admin' : 'member' }), clients, requests },
  });

const rowOf = (name: string) => screen.getByRole('row', { name: new RegExp(name) });

describe('Agency clients', () => {
  it('lists each client with since when, its status, how many of the agency work there and a way in', () => {
    render({
      clients: [
        buildAgencyClient({ id: 41, name: 'Contoso', peopleCount: 2 }),
        buildAgencyClient({
          id: 42,
          name: 'Litware',
          slug: 'litware',
          source: 'requested_by_agency',
          accountStatus: 'trial_active',
          peopleCount: 0,
          canOpen: false,
        }),
      ],
    });

    const contoso = within(rowOf('Contoso'));
    expect(contoso.getByRole('link', { name: 'Contoso' })).toHaveAttribute('href', '/agency/northwind/clients/41');
    expect(contoso.getByText('Oct 2, 2026')).toBeInTheDocument();
    expect(contoso.getByText('Proposed by you')).toBeInTheDocument();
    expect(contoso.getByText('Active Customer')).toBeInTheDocument();
    expect(contoso.getByRole('link', { name: 'Open Contoso' })).toHaveAttribute('href', '/company/contoso/projects');

    const litware = within(rowOf('Litware'));
    expect(litware.getByText('Accepted your request')).toBeInTheDocument();
    expect(litware.getByText('Trial – Active')).toBeInTheDocument();
    expect(litware.queryByRole('link', { name: 'Open Litware' })).not.toBeInTheDocument();
    expect(litware.getByText('You are not a member')).toBeInTheDocument();
  });

  it('says so when the agency has no clients yet', () => {
    render({ clients: [], requests: [] });

    expect(screen.getByText('No clients yet')).toBeInTheDocument();
    expect(screen.getByText('Nothing waiting for an answer.')).toBeInTheDocument();
  });

  it('lists the open proposals and requests with their state', () => {
    render({
      requests: [
        buildAgencyClientRequest({ id: 5, workspaceName: 'Fabrikam', email: 'cto@fabrikam.com' }),
        buildAgencyClientRequest({
          id: 6,
          kind: 'request',
          state: 'awaiting_approval',
          email: 'admin@tailspin.com',
          workspaceName: null,
          companyName: 'Tailspin',
        }),
      ],
    });

    const proposal = within(rowOf('Fabrikam'));
    expect(proposal.getByText('New workspace')).toBeInTheDocument();
    expect(proposal.getByText('cto@fabrikam.com')).toBeInTheDocument();
    expect(proposal.getByText('Waiting for the client')).toBeInTheDocument();
    expect(proposal.getByText('Dec 15, 2026')).toBeInTheDocument();

    const request = within(rowOf('Tailspin'));
    expect(request.getByText('Existing workspace')).toBeInTheDocument();
    expect(request.getByText('Waiting for Aixle')).toBeInTheDocument();
    expect(request.queryByRole('button', { name: /Resend/ })).not.toBeInTheDocument();
  });

  it('sends a pending proposal again', async () => {
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Resend the proposal to cto@fabrikam.com' }));

    expect(router.post).toHaveBeenCalledWith(
      '/agency/northwind/client_requests/5/resend',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('withdraws a proposal once confirmed', async () => {
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Withdraw the proposal to cto@fabrikam.com' }));
    const dialog = await screen.findByRole('dialog', { name: 'Withdraw the proposal' });
    expect(router.delete).not.toHaveBeenCalled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Withdraw' }));

    expect(router.delete).toHaveBeenCalledWith(
      '/agency/northwind/client_requests/5',
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('proposes a new workspace to a client', async () => {
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Add a client' }));
    const dialog = await screen.findByRole('dialog', { name: 'Add a client' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: "Client's email" }), 'ceo@adatum.com');
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Workspace name' }), 'Adatum');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Send proposal' }));

    expect(router.post).toHaveBeenCalledWith(
      '/agency/northwind/client_requests',
      { kind: 'proposal', email: 'ceo@adatum.com', workspaceName: 'Adatum' },
      expect.anything(),
    );
  });

  it('asks an existing workspace to accept the agency, by the email of one of its admins', async () => {
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Add a client' }));
    const dialog = await screen.findByRole('dialog', { name: 'Add a client' });
    await userEvent.click(within(dialog).getByText('Existing workspace'));
    expect(within(dialog).queryByRole('textbox', { name: 'Workspace name' })).not.toBeInTheDocument();
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Email of one of its admins' }), 'it@adatum.com');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Send request' }));

    expect(router.post).toHaveBeenCalledWith(
      '/agency/northwind/client_requests',
      { kind: 'request', email: 'it@adatum.com' },
      expect.anything(),
    );
  });

  it('asks for a name before proposing a workspace, and shows what the server refused', async () => {
    vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
      options?.onError?.({ email: 'Use the address of the company, not a personal one' });
      options?.onFinish?.({} as never);
    });
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Add a client' }));
    const dialog = await screen.findByRole('dialog', { name: 'Add a client' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: "Client's email" }), 'me@gmail.com');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Send proposal' }));

    expect(within(dialog).getByText('Name the workspace')).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();

    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Workspace name' }), 'Mine');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Send proposal' }));

    expect(await within(dialog).findByText('Use the address of the company, not a personal one')).toBeInTheDocument();
  });

  it('offers an agency member neither adding clients nor acting on requests', () => {
    render({ canManage: false });

    expect(screen.queryByRole('button', { name: 'Add a client' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Resend|Withdraw/ })).not.toBeInTheDocument();
    expect(within(rowOf('Fabrikam')).getByText('Waiting for the client')).toBeInTheDocument();
  });
});
