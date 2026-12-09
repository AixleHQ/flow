import { Head, Link, usePage } from '@inertiajs/react';
import { Badge, Group, Stack, Text } from '@mantine/core';
import {
  IconCircleCheck,
  IconClock,
  IconCreditCard,
  IconGauge,
  IconHourglass,
  IconKey,
  IconMessageQuestion,
  IconX,
} from '@tabler/icons-react';
import { formatDistanceToNowStrict } from 'date-fns';
import type { ReactNode } from 'react';

import { AgencyLayout, type AgencyShared } from 'layouts/AgencyLayout';
import { AuthLayout } from 'layouts/AuthLayout';

import { EmptyState } from 'shared/ui';
import { PageHeader } from 'shared/ui/PageHeader';

import classes from './Index.module.css';

type AttentionKind =
  'failed_run' | 'waiting_step' | 'quota_stop' | 'agent_login' | 'billing_blocked' | 'trial_over' | 'trial_ending';

interface AttentionItem {
  kind: AttentionKind;
  companyId: number;
  companyName: string;
  companySlug: string;
  title: string;
  detail: string | null;
  at: string | null;
  path: string;
}

interface PageProps {
  items: AttentionItem[];
  [key: string]: unknown;
}

const KINDS: Record<AttentionKind, { one: string; many: string; icon: ReactNode; tone: string }> = {
  failed_run: { one: 'failed run', many: 'failed runs', icon: <IconX size={16} />, tone: classes.toneDanger },
  waiting_step: {
    one: 'step waiting',
    many: 'steps waiting',
    icon: <IconMessageQuestion size={16} />,
    tone: classes.toneAction,
  },
  quota_stop: { one: 'quota stop', many: 'quota stops', icon: <IconGauge size={16} />, tone: classes.toneAction },
  agent_login: { one: 'agent sign-in', many: 'agent sign-ins', icon: <IconKey size={16} />, tone: classes.toneAction },
  billing_blocked: {
    one: 'payment failed',
    many: 'payments failed',
    icon: <IconCreditCard size={16} />,
    tone: classes.toneDanger,
  },
  trial_over: { one: 'trial over', many: 'trials over', icon: <IconHourglass size={16} />, tone: classes.toneDanger },
  trial_ending: { one: 'trial ending', many: 'trials ending', icon: <IconClock size={16} />, tone: classes.toneInfo },
};

const KIND_ORDER = Object.keys(KINDS) as AttentionKind[];

const countLabel = (kind: AttentionKind, count: number) =>
  `${count} ${count === 1 ? KINDS[kind].one : KINDS[kind].many}`;

function countsByKind(items: AttentionItem[]): [AttentionKind, number][] {
  const counts = new Map<AttentionKind, number>();
  items.forEach((item) => counts.set(item.kind, (counts.get(item.kind) ?? 0) + 1));
  return KIND_ORDER.filter((kind) => counts.has(kind)).map((kind) => [kind, counts.get(kind) ?? 0]);
}

function groupByWorkspace(items: AttentionItem[]) {
  const groups = new Map<number, { name: string; items: AttentionItem[] }>();
  items.forEach((item) => {
    const group = groups.get(item.companyId) ?? { name: item.companyName, items: [] };
    group.items.push(item);
    groups.set(item.companyId, group);
  });
  return [...groups.entries()].map(([companyId, group]) => ({ companyId, ...group }));
}

function KindCounts({ items }: { items: AttentionItem[] }) {
  return (
    <Group gap={6}>
      {countsByKind(items).map(([kind, count]) => (
        <Badge key={kind} size="sm" variant="light" color="gray">
          {countLabel(kind, count)}
        </Badge>
      ))}
    </Group>
  );
}

function AttentionRow({ item }: { item: AttentionItem }) {
  const kind = KINDS[item.kind];

  return (
    <li className={classes.row}>
      <span className={`${classes.iconChip} ${kind.tone}`} aria-hidden="true">
        {kind.icon}
      </span>
      <div className={classes.body}>
        <Link href={item.path} className={classes.title}>
          {item.title}
        </Link>
        <Text size="xs" c="var(--app-text-tertiary)" lineClamp={2}>
          {[item.detail, item.at && formatDistanceToNowStrict(new Date(item.at), { addSuffix: true })]
            .filter(Boolean)
            .join(' · ')}
        </Text>
      </div>
    </li>
  );
}

export default function AttentionIndex({ items }: PageProps) {
  const workspaces = groupByWorkspace(items);
  const { agency } = usePage<{ agency?: AgencyShared }>().props;
  const Layout = agency ? AgencyLayout : AuthLayout;
  const scope = agency ? `${agency.name}'s clients you work in` : 'every workspace you are in';

  return (
    <Layout>
      <Head title="Needs attention" />
      <Stack gap="md" maw={880} mx="auto" w="100%">
        <PageHeader
          title="Needs attention"
          subtitle={`Across ${scope}: failed runs, steps waiting for an answer, runs stopped on a provider quota, agent sign-ins that stopped working, and billing.`}
          mb={0}
        />

        {items.length === 0 ? (
          <EmptyState
            icon={<IconCircleCheck size={22} />}
            title="Nothing needs you"
            description={`No failed run, waiting step, quota stop, agent sign-in or billing issue across ${scope}.`}
          />
        ) : (
          <>
            <KindCounts items={items} />
            {workspaces.map((workspace) => (
              <section key={workspace.companyId} aria-label={workspace.name}>
                <Group justify="space-between" mb={6} gap="xs">
                  <Text component="h2" fz="md" fw={600} m={0}>
                    {workspace.name}
                  </Text>
                  <KindCounts items={workspace.items} />
                </Group>
                <ul className={classes.list}>
                  {workspace.items.map((item, index) => (
                    <AttentionRow key={`${item.kind}-${item.path}-${index}`} item={item} />
                  ))}
                </ul>
              </section>
            ))}
          </>
        )}
      </Stack>
    </Layout>
  );
}
