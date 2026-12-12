import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildSharedPermissions } from 'test/factories/sharedProps';
import { inertiaState } from 'test/inertiaMock';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import { companySettingsGoogleWorkspaceConnectionPath, companySettingsGoogleWorkspacePath } from 'shared/routes';

import GoogleWorkspacePage from './GoogleWorkspacePage';

const PRESETS = [
  { key: 'mail_read', label: 'Mail: read', description: 'Read messages.', writes: false, allowed: true },
  { key: 'calendar_read', label: 'Calendar: read', description: 'Read events.', writes: false, allowed: true },
  { key: 'mail_write', label: 'Mail: organise and draft', description: 'Also sends.', writes: true, allowed: false },
];

const CONNECTION = {
  id: 31,
  name: 'Anna Agent',
  account: 'anna@acme.com',
  permissions: ['mail_read', 'calendar_read'],
  status: 'connected' as const,
  connectedAt: '2026-12-12T09:00:00Z',
};

const renderWith = (overrides: Record<string, unknown> = {}) =>
  renderAuthedPage(<GoogleWorkspacePage />, {
    props: {
      permissions: buildSharedPermissions({ isClientAdmin: true }),
      company: { name: 'Acme' },
      callbackUrl: 'https://flow.example.com/oauth/callback',
      client: null,
      personalConnections: false,
      presets: PRESETS,
      connections: [],
      ...overrides,
    },
  });

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Company/Settings/GoogleWorkspacePage', () => {
  it('walks through creating the client, with the redirect URI to paste', () => {
    renderWith();

    expect(screen.getByText(/set it to Internal/)).toBeInTheDocument();
    expect(screen.getByText('https://flow.example.com/oauth/callback')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Copy' })).toBeInTheDocument();
    expect(screen.getByText('Nobody has connected yet.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Remove client' })).not.toBeInTheDocument();
  });

  it('saves the client, the switch and the permissions people may grant', async () => {
    renderWith();

    await userEvent.type(screen.getByLabelText('Client ID'), '123-abc.apps.googleusercontent.com');
    await userEvent.type(screen.getByLabelText('Client secret'), 'shh');
    await userEvent.click(screen.getByRole('switch', { name: 'People may connect their own Google account' }));
    await userEvent.click(screen.getByRole('checkbox', { name: /Calendar: read/ }));
    await userEvent.click(screen.getByRole('checkbox', { name: /Mail: organise and draft/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(router.patch).toHaveBeenCalledWith(
      companySettingsGoogleWorkspacePath(),
      {
        client_id: '123-abc.apps.googleusercontent.com',
        client_secret: 'shh',
        personal_connections: true,
        presets: ['mail_read', 'mail_write'],
      },
      expect.anything(),
    );
  });

  it('keeps the stored secret when the field is left blank', () => {
    renderWith({ client: { clientId: '123-abc.apps.googleusercontent.com' }, personalConnections: true });

    expect(screen.getByLabelText('Client ID')).toHaveValue('123-abc.apps.googleusercontent.com');
    expect(screen.getByPlaceholderText('Stored — leave blank to keep')).toBeInTheDocument();
    expect(screen.getByRole('switch', { name: 'People may connect their own Google account' })).toBeChecked();
  });

  it('empties the form once the client is removed', () => {
    const { rerender } = renderWith({ client: { clientId: '123-abc.apps.googleusercontent.com' } });

    inertiaState.pageProps = { ...inertiaState.pageProps, client: null };
    rerender(<GoogleWorkspacePage />);

    expect(screen.getByLabelText('Client ID')).toHaveValue('');
  });

  it('shows why a save was refused', () => {
    renderWith({ errors: { base: 'Paste the client secret too.' } });

    expect(screen.getByRole('alert')).toHaveTextContent('Paste the client secret too.');
  });

  it('lists who connected and removes a connection after confirmation', async () => {
    renderWith({ client: { clientId: '123-abc.apps.googleusercontent.com' }, connections: [CONNECTION] });

    const row = screen.getByRole('row', { name: /Anna Agent/ });
    expect(within(row).getByText('anna@acme.com')).toBeInTheDocument();
    expect(within(row).getByText('Mail: read')).toBeInTheDocument();
    expect(within(row).getByText('Calendar: read')).toBeInTheDocument();
    expect(within(row).queryByText('Needs reconnect')).not.toBeInTheDocument();

    await userEvent.click(within(row).getByRole('button', { name: 'Remove Anna Agent' }));
    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/revokes Flow's access at Google/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));

    expect(router.delete).toHaveBeenCalledWith(companySettingsGoogleWorkspaceConnectionPath(31));
  });

  it('marks a connection that has to be made again', () => {
    renderWith({
      client: { clientId: '123-abc.apps.googleusercontent.com' },
      connections: [{ ...CONNECTION, status: 'needs_reconnect' as const }],
    });

    expect(within(screen.getByRole('row', { name: /Anna Agent/ })).getByText('Needs reconnect')).toBeInTheDocument();
  });

  it('removes the client after confirmation', async () => {
    renderWith({ client: { clientId: '123-abc.apps.googleusercontent.com' } });

    await userEvent.click(screen.getByRole('button', { name: 'Remove client' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Remove client' }));

    expect(router.delete).toHaveBeenCalledWith(companySettingsGoogleWorkspacePath());
  });
});
