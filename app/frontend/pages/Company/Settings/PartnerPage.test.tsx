import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildSharedSettings } from 'test/factories/sharedProps';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import PartnerPage from './PartnerPage';

const partner = {
  agencyName: 'Northwind Partners',
  since: '2026-10-01T09:00:00Z',
  until: null,
  contactEmail: 'hello@northwind.test',
  people: [
    {
      id: 11,
      name: 'Pia Consultant',
      email: 'pia@northwind.test',
      role: 'admin' as const,
      lastActiveAt: '2026-12-01T10:00:00Z',
    },
    { id: 12, name: 'Quinn Tester', email: 'quinn@northwind.test', role: 'viewer' as const, lastActiveAt: null },
  ],
  handover: {
    triggers: [
      {
        id: 5,
        name: 'Nightly import',
        eventType: 'schedule',
        projectId: 3,
        projectName: 'Data',
        runsAs: 'Pia Consultant',
      },
    ],
    peopleWithoutAgent: [{ id: 21, name: 'Rae Owner' }],
  },
};

const request = (overrides: Record<string, unknown> = {}) => ({
  id: 9,
  agencyName: 'Contoso Agency',
  requestedBy: 'Sam Seller',
  createdAt: '2026-12-02T09:00:00Z',
  expiresAt: '2026-12-16T09:00:00Z',
  needsApproval: false,
  ...overrides,
});

const render = (props: Record<string, unknown> = {}) =>
  renderAuthedPage(<PartnerPage />, {
    props: {
      partner: null,
      past: [],
      requests: [],
      awaitingApproval: [],
      canAnswer: true,
      settings: buildSharedSettings({ agencies: true }),
      ...props,
    },
  });

afterEach(() => {
  vi.clearAllMocks();
});

describe('Company/Settings/PartnerPage', () => {
  it('shows the partner, its people here with their role, and the hand-over list', () => {
    render({ partner });

    expect(screen.getByRole('tab', { name: 'Partner', selected: true })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Northwind Partners' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'hello@northwind.test' })).toHaveAttribute(
      'href',
      'mailto:hello@northwind.test',
    );

    const pia = screen.getByRole('row', { name: /Pia Consultant/ });
    expect(within(pia).getByText('pia@northwind.test · via Northwind Partners')).toBeInTheDocument();
    expect(within(pia).getByText('Admin')).toBeInTheDocument();
    const quinn = screen.getByRole('row', { name: /Quinn Tester/ });
    expect(within(quinn).getByText('Viewer')).toBeInTheDocument();
    expect(within(quinn).getByText('Never')).toBeInTheDocument();

    expect(screen.getByText('Nightly import in Data')).toBeInTheDocument();
    expect(screen.getByText('· runs as Pia Consultant')).toBeInTheDocument();
    expect(screen.getByText('Rae Owner')).toBeInTheDocument();
  });

  it('says how to ask us to end the partnership, and offers no way to remove anyone', () => {
    render({ partner });

    expect(screen.getByText(/Only we can end a partnership/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'support@aixle.com' })).toHaveAttribute('href', 'mailto:support@aixle.com');
    expect(screen.queryByRole('button', { name: /remove/i })).not.toBeInTheDocument();
  });

  it('shows an empty state and past partners when no agency works here now', () => {
    render({
      past: [{ agencyName: 'Old Agency', since: '2025-01-10T00:00:00Z', until: '2025-06-10T00:00:00Z' }],
    });

    expect(screen.getByText('No partner works here')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Past partners' })).toBeInTheDocument();
    expect(screen.getByText('Old Agency')).toBeInTheDocument();
  });

  it('accepts a pending request once the admin confirms what it means', async () => {
    const user = userEvent.setup();
    render({ requests: [request()] });

    expect(screen.getByText('Contoso Agency asks to work in this workspace')).toBeInTheDocument();
    expect(screen.getByText(/Sam Seller asked/)).toBeInTheDocument();
    expect(screen.queryByText('No partner works here')).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Accept' }));
    const dialog = await screen.findByRole('dialog', { name: 'Accept Contoso Agency?' });
    expect(within(dialog).getByText(/run agents on the agency's own model accounts/)).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
    await user.click(within(dialog).getByRole('button', { name: 'Accept' }));

    expect(router.post).toHaveBeenCalledWith('/company/settings/partner/requests/9/accept', {}, expect.anything());
  });

  it('declines a pending request', async () => {
    const user = userEvent.setup();
    render({ requests: [request()] });

    await user.click(screen.getByRole('button', { name: 'Decline' }));

    expect(router.post).toHaveBeenCalledWith('/company/settings/partner/requests/9/decline', {}, expect.anything());
  });

  it('says a paying workspace waits for us to confirm', () => {
    render({ requests: [request({ needsApproval: true })] });

    expect(screen.getByText(/we confirm the partnership before it starts/)).toBeInTheDocument();
  });

  it('shows a request without the answer buttons to an admin who may not answer it', () => {
    render({ requests: [request()], canAnswer: false });

    expect(screen.queryByRole('button', { name: 'Accept' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Decline' })).not.toBeInTheDocument();
    expect(screen.getByText("Only the workspace's own admins can answer.")).toBeInTheDocument();
  });

  it('lists a request accepted and waiting for our confirmation', () => {
    render({ awaitingApproval: [request({ id: 10, agencyName: 'Fabrikam', needsApproval: true })] });

    expect(screen.getByText('Fabrikam')).toBeInTheDocument();
    expect(screen.getByText('Waiting for us')).toBeInTheDocument();
  });
});
