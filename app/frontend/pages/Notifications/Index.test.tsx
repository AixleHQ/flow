import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildNotification } from 'test/factories/notification';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import NotificationsIndex from './Index';

type PageProps = Parameters<typeof NotificationsIndex>[0];

const renderInbox = (overrides: Partial<PageProps> = {}, unreadCount = 1) => {
  const props: PageProps = {
    notifications: [buildNotification()],
    hasMore: false,
    limit: 50,
    filters: { tab: 'all', companyId: null, projectId: null },
    counts: { needsAction: 0 },
    options: { companies: [{ id: 1, name: 'Test Company' }], projects: [] },
    ...overrides,
  };
  return renderAuthedPage(<NotificationsIndex {...props} />, {
    props: { ...props, inbox: { unreadCount, stream: 'signed' } },
  });
};

afterEach(() => {
  vi.clearAllMocks();
});

describe('Notifications/Index', () => {
  it('shows each item as its kind words it, linked through the Inbox', () => {
    renderInbox({
      notifications: [
        buildNotification({
          id: 5,
          kind: 'task.commented',
          title: [
            { text: 'Dana', strong: true },
            { text: ' commented on ', strong: false },
            { text: '#12 Fix login', strong: true },
          ],
          quote: 'Looks done to me',
          meta: ['Web', 'Tasks'],
        }),
      ],
    });

    const link = screen.getByRole('link', { name: /Dana commented on #12 Fix login/ });
    expect(link).toHaveAttribute('href', '/notifications/5');
    expect(link).toHaveTextContent('Unread:');
    expect(screen.getByText('Looks done to me')).toBeInTheDocument();
    expect(screen.getByText(/^Web · Tasks · /)).toBeInTheDocument();
  });

  it('names the workspace of each item only for someone in more than one', () => {
    const companies = [
      { id: 1, name: 'Test Company' },
      { id: 2, name: 'Acme' },
    ];
    renderInbox({ options: { companies, projects: [] } });

    expect(screen.getByText(/^Test Company · Web · Run #42 · /)).toBeInTheDocument();
  });

  it('lists what a release changed, a few at first, with its changelog opened through the Inbox', async () => {
    const highlights = Array.from({ length: 7 }, (_, index) => ({
      area: `Area ${index + 1}`,
      text: `Change ${index + 1}.`,
    }));
    renderInbox({
      notifications: [
        buildNotification({
          id: 11,
          kind: 'release.published',
          category: 'product',
          icon: 'sparkles',
          tone: 'info',
          title: [
            { text: "What's new in Aixle Flow ", strong: false },
            { text: '1.30.0', strong: true },
          ],
          meta: [],
          projectId: null,
          projectName: undefined,
          companyId: null,
          companyName: undefined,
          highlights,
        }),
      ],
      options: {
        companies: [
          { id: 1, name: 'Test Company' },
          { id: 2, name: 'Acme' },
        ],
        projects: [],
      },
    });

    expect(screen.getByRole('link', { name: /What's new in Aixle Flow 1\.30\.0/ })).toHaveAttribute(
      'href',
      '/notifications/11',
    );
    expect(screen.getByText(/— Change 5\.$/)).toBeInTheDocument();
    expect(screen.queryByText(/— Change 6\.$/)).not.toBeInTheDocument();
    expect(screen.getByText(/ ago$/)).not.toHaveTextContent('·');

    await userEvent.click(screen.getByRole('button', { name: 'Show 2 more' }));

    expect(screen.getByText(/— Change 7\.$/)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /more/ })).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Read the full changelog' })).toHaveAttribute('href', '/notifications/11');
  });

  it('offers the action of an item that still needs the person', () => {
    renderInbox({
      notifications: [buildNotification({ id: 9, needsAction: true, actionLabel: 'Open run', tone: 'action' })],
    });

    expect(screen.getByRole('link', { name: 'Open run' })).toHaveAttribute('href', '/notifications/9');
  });

  it('marks an item read and archives it from its menu', async () => {
    renderInbox({ notifications: [buildNotification({ id: 7 })] });

    await userEvent.click(screen.getByRole('button', { name: 'More actions' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Mark as read' }));
    expect(router.patch).toHaveBeenCalledWith('/notifications/7', { state: 'read' }, expect.anything());

    await userEvent.click(screen.getByRole('button', { name: 'More actions' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Archive' }));
    expect(router.patch).toHaveBeenCalledWith('/notifications/7', { state: 'archived' }, expect.anything());
  });

  it('mutes the project of an item or turns its kind off, from its menu', async () => {
    renderInbox({ notifications: [buildNotification({ id: 7, projectId: 3, projectName: 'Web' })] });

    await userEvent.click(screen.getByRole('button', { name: 'More actions' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Mute Web' }));
    expect(router.post).toHaveBeenCalledWith('/profile/notification_mutes', { project_id: 3 }, expect.anything());

    await userEvent.click(screen.getByRole('button', { name: 'More actions' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Stop notifying me about this' }));
    expect(router.patch).toHaveBeenCalledWith(
      '/profile/notifications',
      { kinds: { 'run.failed.mine': false } },
      expect.anything(),
    );
  });

  it('switches tabs, marks everything read and loads older items', async () => {
    renderInbox({ hasMore: true, counts: { needsAction: 2 } }, 3);

    await userEvent.click(screen.getByRole('radio', { name: /Needs your action/ }));
    expect(router.get).toHaveBeenCalledWith('/notifications', { tab: 'needs_action' }, expect.anything());

    await userEvent.click(screen.getByRole('button', { name: 'Mark all as read' }));
    expect(router.post).toHaveBeenCalledWith(
      '/notifications/mark_all_read',
      { company_id: null, project_id: null },
      expect.anything(),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Load older' }));
    expect(router.get).toHaveBeenLastCalledWith('/notifications', { tab: 'all', limit: 100 }, expect.anything());
  });

  it('says what an empty tab means, and has nothing to mark read', () => {
    renderInbox({ notifications: [], filters: { tab: 'needs_action', companyId: null, projectId: null } }, 0);

    expect(screen.getByText('Nothing waits for you')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Mark all as read' })).toBeDisabled();
  });

  it('groups items by day', () => {
    renderInbox({
      notifications: [
        buildNotification({ id: 1 }),
        buildNotification({ id: 2, lastOccurredAt: '2026-01-02T10:00:00Z' }),
      ],
    });

    expect(within(screen.getByRole('region', { name: 'Today' })).getAllByRole('listitem')).toHaveLength(1);
    expect(within(screen.getByRole('region', { name: 'Earlier' })).getAllByRole('listitem')).toHaveLength(1);
  });
});
