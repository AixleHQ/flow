import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import ProfileNotifications from './Notifications';

type PageProps = Parameters<typeof ProfileNotifications>[0];

const settings = (overrides: Partial<PageProps['settings']> = {}): PageProps['settings'] => ({
  categories: [
    {
      key: 'needs_action',
      label: 'Needs your action',
      rows: [
        {
          key: 'step.awaiting_decision',
          label: 'A step is waiting for your decision',
          description: 'An interactive step in your run needs you to finish its session or skip it.',
          passesMute: true,
          adminsOnly: false,
          variants: [{ key: 'step.awaiting_decision', label: null, default: true, enabled: true }],
        },
      ],
    },
    {
      key: 'runs',
      label: 'Runs',
      rows: [
        {
          key: 'run.finished',
          label: 'A run finished',
          description: null,
          passesMute: false,
          adminsOnly: false,
          variants: [
            { key: 'run.finished.mine', label: 'Runs I started', default: true, enabled: true },
            { key: 'run.finished.trigger', label: 'Runs a trigger started as me', default: false, enabled: false },
          ],
        },
      ],
    },
  ],
  mutedProjects: [{ id: 4, name: 'Legacy', companyName: 'Test Company' }],
  mutableProjects: [{ id: 5, name: 'Web', companyName: 'Test Company' }],
  mutedCompanies: [{ id: 7, name: 'Quiet Client' }],
  mutableCompanies: [{ id: 8, name: 'Busy Client' }],
  digest: false,
  customized: false,
  ...overrides,
});

const renderSettings = (overrides: Partial<PageProps['settings']> = {}) => {
  const props: PageProps = { settings: settings(overrides) };
  return renderAuthedPage(<ProfileNotifications {...props} />, { props });
};

afterEach(() => {
  vi.clearAllMocks();
});

describe('Profile/Notifications', () => {
  it('saves a switch and a variant as soon as they change', async () => {
    renderSettings();

    await userEvent.click(screen.getByRole('switch', { name: 'A step is waiting for your decision' }));
    expect(router.patch).toHaveBeenCalledWith(
      '/profile/notifications',
      { kinds: { 'step.awaiting_decision': false } },
      expect.anything(),
    );

    await userEvent.click(screen.getByRole('checkbox', { name: 'Runs a trigger started as me' }));
    expect(router.patch).toHaveBeenCalledWith(
      '/profile/notifications',
      { kinds: { 'run.finished.trigger': true } },
      expect.anything(),
    );
    expect(screen.getByText('Sent from muted projects and workspaces too.')).toBeInTheDocument();
  });

  it('unmutes a muted project', async () => {
    renderSettings();

    await userEvent.click(screen.getByRole('button', { name: 'Unmute' }));

    expect(router.delete).toHaveBeenCalledWith('/profile/notification_mutes/4', expect.anything());
  });

  it('offers a reset only once something differs from the defaults', async () => {
    const { unmount } = renderSettings();
    expect(screen.queryByRole('button', { name: 'Reset to defaults' })).not.toBeInTheDocument();
    unmount();

    renderSettings({ customized: true });
    await userEvent.click(screen.getByRole('button', { name: 'Reset to defaults' }));
    expect(router.post).toHaveBeenCalledWith('/profile/notifications/reset', {}, expect.anything());
  });

  it('mutes and unmutes a whole workspace', async () => {
    renderSettings();

    await userEvent.click(screen.getByRole('button', { name: 'Unmute Quiet Client' }));
    expect(router.delete).toHaveBeenCalledWith('/profile/notification_company_mutes/7', expect.anything());

    await userEvent.click(screen.getByRole('combobox', { name: 'Mute a workspace' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Busy Client' }));
    expect(router.post).toHaveBeenCalledWith(
      '/profile/notification_company_mutes',
      { company_id: '8' },
      expect.anything(),
    );
  });

  it('offers no workspace mute to someone in one workspace', () => {
    renderSettings({ mutedCompanies: [], mutableCompanies: [{ id: 8, name: 'Busy Client' }] });

    expect(screen.queryByRole('heading', { name: 'Muted workspaces' })).not.toBeInTheDocument();
  });

  it('turns the daily digest email on and off', async () => {
    const { unmount } = renderSettings();
    await userEvent.click(screen.getByRole('switch', { name: 'Daily digest email' }));
    expect(router.patch).toHaveBeenCalledWith('/profile/notifications', { digest: true }, expect.anything());
    unmount();

    renderSettings({ digest: true });
    await userEvent.click(screen.getByRole('switch', { name: 'Daily digest email' }));
    expect(router.patch).toHaveBeenCalledWith('/profile/notifications', { digest: false }, expect.anything());
  });
});
