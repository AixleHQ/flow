import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Anchor,
  Badge,
  Button,
  Group,
  Menu,
  SegmentedControl,
  Select,
  Stack,
  Text,
  Title,
  VisuallyHidden,
} from '@mantine/core';
import { notifications as toasts } from '@mantine/notifications';
import {
  IconArchive,
  IconArrowsExchange,
  IconAt,
  IconBan,
  IconBell,
  IconBellOff,
  IconBuilding,
  IconCheck,
  IconChecks,
  IconClipboardCheck,
  IconClock,
  IconDots,
  IconGauge,
  IconInbox,
  IconKey,
  IconMail,
  IconMailOpened,
  IconMessage,
  IconPlayerPause,
  IconPlug,
  IconSettings,
  IconShield,
  IconSparkles,
  IconUserCheck,
  IconUserPlus,
  IconUserQuestion,
  IconUsers,
  IconVolume3,
  IconX,
} from '@tabler/icons-react';
import { formatDistanceToNowStrict, isToday, isYesterday } from 'date-fns';
import { Fragment, useState, type ReactNode } from 'react';

import type { Notification } from '@/types/generated';
import { AuthLayout } from 'layouts/AuthLayout';

import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import {
  markAllReadNotificationsPath,
  notificationPath,
  notificationsPath,
  profileNotificationMutesPath,
  profileNotificationsPath,
} from 'shared/routes';
import { EmptyState, type SharedProps } from 'shared/ui';

import classes from './Index.module.css';

type Tab = 'all' | 'unread' | 'needs_action';

interface Option {
  id: number;
  name: string;
  companyId?: number;
}

interface PageProps {
  notifications: Notification[];
  hasMore: boolean;
  limit: number;
  filters: { tab: Tab; companyId: number | null; projectId: number | null };
  counts?: { needsAction: number };
  options?: { companies: Option[]; projects: Option[] };
  [key: string]: unknown;
}

const PAGE = 50;

const ICONS: Record<string, ReactNode> = {
  pause: <IconPlayerPause size={16} />,
  key: <IconKey size={16} />,
  plug: <IconPlug size={16} />,
  user_question: <IconUserQuestion size={16} />,
  x: <IconX size={16} />,
  check: <IconCheck size={16} />,
  ban: <IconBan size={16} />,
  gauge: <IconGauge size={16} />,
  switch: <IconArrowsExchange size={16} />,
  user_plus: <IconUserPlus size={16} />,
  message: <IconMessage size={16} />,
  users: <IconUsers size={16} />,
  clock: <IconClock size={16} />,
  shield: <IconShield size={16} />,
  user_check: <IconUserCheck size={16} />,
  clipboard_check: <IconClipboardCheck size={16} />,
  building: <IconBuilding size={16} />,
  sparkles: <IconSparkles size={16} />,
  at: <IconAt size={16} />,
};

const HIGHLIGHTS_SHOWN = 5;

const TONE_CLASS: Record<string, string> = {
  action: classes.toneAction,
  danger: classes.toneDanger,
  success: classes.toneSuccess,
  info: classes.toneInfo,
  tip: classes.toneTip,
};

function dayLabel(iso: string): string {
  const date = new Date(iso);
  if (isToday(date)) return 'Today';
  if (isYesterday(date)) return 'Yesterday';
  return 'Earlier';
}

function groupByDay(items: Notification[]): [string, Notification[]][] {
  const groups = new Map<string, Notification[]>();
  for (const item of items) {
    const label = dayLabel(item.lastOccurredAt);
    groups.set(label, [...(groups.get(label) ?? []), item]);
  }
  return [...groups.entries()];
}

function visit(query: Record<string, string | number | null | undefined>) {
  const data = Object.fromEntries(Object.entries(query).filter(([, value]) => value != null && value !== ''));
  router.get(notificationsPath(), data, { preserveState: true, preserveScroll: true, replace: true });
}

function change(notification: Notification, state: 'read' | 'unread' | 'archived') {
  router.patch(notificationPath(notification.id), { state }, { preserveScroll: true, preserveState: true });
}

function turnOff(notification: Notification) {
  router.patch(
    profileNotificationsPath(),
    { kinds: { [notification.kind]: false } },
    {
      preserveScroll: true,
      onSuccess: () =>
        toasts.show({ message: `Turned off "${notification.kindLabel}". Notification settings turn it back on.` }),
    },
  );
}

function muteProject(notification: Notification) {
  router.post(profileNotificationMutesPath(), { project_id: notification.projectId }, { preserveScroll: true });
}

function Highlights({ notification }: { notification: Notification }) {
  const [expanded, setExpanded] = useState(false);
  const shown = expanded ? notification.highlights : notification.highlights.slice(0, HIGHLIGHTS_SHOWN);
  const hidden = notification.highlights.length - shown.length;

  return (
    <div className={classes.highlights}>
      <ul className={classes.highlightList}>
        {shown.map((highlight, index) => (
          <li key={index}>
            <strong>{highlight.area}</strong> — {highlight.text}
          </li>
        ))}
      </ul>
      <Group gap="md">
        {hidden > 0 && (
          <Anchor component="button" type="button" size="xs" onClick={() => setExpanded(true)}>
            Show {hidden} more
          </Anchor>
        )}
        <Anchor component={Link} href={notificationPath(notification.id)} size="xs">
          Read the full changelog
        </Anchor>
      </Group>
    </div>
  );
}

function NotificationRow({ notification, showWorkspace }: { notification: Notification; showWorkspace: boolean }) {
  const toneClass = TONE_CLASS[notification.tone] ?? '';
  const meta = [
    ...(showWorkspace && notification.companyName ? [notification.companyName] : []),
    ...notification.meta,
    formatDistanceToNowStrict(new Date(notification.lastOccurredAt), { addSuffix: true }),
  ];

  return (
    <li
      className={`${classes.row} ${notification.unread ? classes.rowUnread : ''}`}
      data-testid="notification-row"
      data-unread={notification.unread || undefined}
    >
      <span className={classes.unreadDot} aria-hidden="true" />
      <span className={`${classes.iconChip} ${toneClass}`} aria-hidden="true">
        {ICONS[notification.icon] ?? <IconBell size={16} />}
      </span>
      <div className={classes.body}>
        <Link href={notificationPath(notification.id)} className={classes.title}>
          {notification.unread && <VisuallyHidden>Unread: </VisuallyHidden>}
          {notification.title.map((segment, index) =>
            segment.strong ? (
              <strong key={index}>{segment.text}</strong>
            ) : (
              <Fragment key={index}>{segment.text}</Fragment>
            ),
          )}
        </Link>
        {notification.quote && <blockquote className={classes.quote}>{notification.quote}</blockquote>}
        {notification.highlights.length > 0 && <Highlights notification={notification} />}
        <Text size="xs" c="var(--app-text-tertiary)" className={classes.meta}>
          {meta.join(' · ')}
        </Text>
      </div>
      <Group gap={6} wrap="nowrap" className={classes.actions}>
        {notification.needsAction && notification.actionLabel && (
          <Button component={Link} href={notificationPath(notification.id)} size="xs" variant="light">
            {notification.actionLabel}
          </Button>
        )}
        <Menu position="bottom-end" withinPortal>
          <Menu.Target>
            <ActionIcon variant="subtle" color="gray" aria-label="More actions">
              <IconDots size={16} />
            </ActionIcon>
          </Menu.Target>
          <Menu.Dropdown>
            {notification.unread ? (
              <Menu.Item leftSection={<IconMailOpened size={14} />} onClick={() => change(notification, 'read')}>
                Mark as read
              </Menu.Item>
            ) : (
              <Menu.Item leftSection={<IconMail size={14} />} onClick={() => change(notification, 'unread')}>
                Mark as unread
              </Menu.Item>
            )}
            <Menu.Item leftSection={<IconArchive size={14} />} onClick={() => change(notification, 'archived')}>
              Archive
            </Menu.Item>
            <Menu.Divider />
            {notification.projectId && notification.projectName && (
              <Menu.Item leftSection={<IconVolume3 size={14} />} onClick={() => muteProject(notification)}>
                Mute {notification.projectName}
              </Menu.Item>
            )}
            <Menu.Item leftSection={<IconBellOff size={14} />} onClick={() => turnOff(notification)}>
              Stop notifying me about this
            </Menu.Item>
            <Menu.Item component={Link} href={profileNotificationsPath()} leftSection={<IconSettings size={14} />}>
              Notification settings
            </Menu.Item>
          </Menu.Dropdown>
        </Menu>
      </Group>
    </li>
  );
}

const EMPTY: Record<Tab, { title: string; description: string }> = {
  all: {
    title: 'Nothing here yet',
    description: 'Runs that need you, tasks assigned to you and changes to your teams show up here.',
  },
  unread: { title: "You're all caught up", description: 'Nothing unread.' },
  needs_action: { title: 'Nothing waits for you', description: 'No step, login or request needs your action.' },
};

export default function NotificationsIndex({ notifications, hasMore, limit, filters, counts, options }: PageProps) {
  const { inbox } = usePage<SharedProps>().props;
  useInertiaCableStream(inbox?.stream, {
    only: ['notifications', 'hasMore', 'counts', 'options'],
    debounceMs: 300,
  });

  const query = { tab: filters.tab, company_id: filters.companyId, project_id: filters.projectId };
  const companies = options?.companies ?? [];
  const projects = (options?.projects ?? []).filter(
    (project) => !filters.companyId || project.companyId === filters.companyId,
  );
  const unreadCount = inbox?.unreadCount ?? 0;
  const needsAction = counts?.needsAction ?? 0;

  return (
    <AuthLayout>
      <Head title="Inbox" />
      <Stack gap="md" maw={880} mx="auto" w="100%">
        <Group justify="space-between" align="center">
          <Title order={2}>Inbox</Title>
          <Group gap="xs">
            <Button
              variant="default"
              size="xs"
              leftSection={<IconChecks size={14} />}
              disabled={unreadCount === 0}
              onClick={() =>
                router.post(
                  markAllReadNotificationsPath(),
                  { company_id: filters.companyId, project_id: filters.projectId },
                  { preserveScroll: true },
                )
              }
            >
              Mark all as read
            </Button>
            <ActionIcon
              component={Link}
              href={profileNotificationsPath()}
              variant="default"
              size="md"
              aria-label="Notification settings"
            >
              <IconSettings size={16} />
            </ActionIcon>
          </Group>
        </Group>

        <Group justify="space-between" gap="sm">
          <SegmentedControl
            size="xs"
            value={filters.tab}
            onChange={(value) => visit({ ...query, tab: value === 'all' ? null : value })}
            data={[
              { value: 'all', label: 'All' },
              {
                value: 'unread',
                label: unreadCount > 0 ? `Unread ${unreadCount > 99 ? '99+' : unreadCount}` : 'Unread',
              },
              {
                value: 'needs_action',
                label: (
                  <Group gap={6} wrap="nowrap" justify="center">
                    <span>Needs your action</span>
                    {needsAction > 0 && (
                      <Badge size="xs" color="orange" variant="filled" circle={needsAction < 10}>
                        {needsAction > 99 ? '99+' : needsAction}
                      </Badge>
                    )}
                  </Group>
                ),
              },
            ]}
          />
          <Group gap="xs">
            {companies.length > 1 && (
              <Select
                size="xs"
                w={180}
                placeholder="All workspaces"
                aria-label="Workspace"
                clearable
                value={filters.companyId ? String(filters.companyId) : null}
                data={companies.map((company) => ({ value: String(company.id), label: company.name }))}
                onChange={(value) => visit({ ...query, company_id: value, project_id: null })}
              />
            )}
            {projects.length > 0 && (
              <Select
                size="xs"
                w={200}
                placeholder="All projects"
                aria-label="Project"
                clearable
                searchable
                value={filters.projectId ? String(filters.projectId) : null}
                data={projects.map((project) => ({ value: String(project.id), label: project.name }))}
                onChange={(value) => visit({ ...query, project_id: value })}
              />
            )}
          </Group>
        </Group>

        {notifications.length === 0 ? (
          <EmptyState icon={<IconInbox size={22} />} {...EMPTY[filters.tab]} />
        ) : (
          groupByDay(notifications).map(([label, items]) => (
            <section key={label} aria-label={label}>
              <Text size="xs" fw={600} tt="uppercase" c="var(--app-text-tertiary)" mb={6} className={classes.dayLabel}>
                {label}
              </Text>
              <ul className={classes.list}>
                {items.map((notification) => (
                  <NotificationRow
                    key={notification.id}
                    notification={notification}
                    showWorkspace={companies.length > 1}
                  />
                ))}
              </ul>
            </section>
          ))
        )}

        {hasMore && (
          <Group justify="center">
            <Button variant="subtle" size="xs" onClick={() => visit({ ...query, limit: limit + PAGE })}>
              Load older
            </Button>
          </Group>
        )}
      </Stack>
    </AuthLayout>
  );
}
