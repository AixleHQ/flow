import { Link, router } from '@inertiajs/react';
import { Anchor, Box, Button, Card, Group, Radio, SimpleGrid, Stack, Text, Title } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { useState } from 'react';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyProjectSettingsPath, companyWorkersPath } from 'shared/routes';
import { ReservationsPausedAlert, StatusBadge } from 'shared/ui';

import classes from './SettingsPage.module.css';

const PRIORITY_LABEL: Record<string, string> = { high: 'High', normal: 'Normal', low: 'Low' };

const QUEUE_ORDERS = [
  {
    value: 'oldest_work',
    label: 'Oldest work first',
    recommended: true,
    description: 'The task filed earliest goes first. Runs without a task count from when the run started.',
  },
  {
    value: 'furthest_along',
    label: 'Furthest along first',
    description:
      'The task furthest right on the board goes first, so work closest to done finishes before new work starts.',
  },
  {
    value: 'task_priority',
    label: 'Task priority first',
    description: 'Critical, then high, medium and low; tasks without a priority count as medium. Then oldest work.',
  },
  { value: 'arrival', label: 'Order of arrival', description: 'Sessions run in the order they joined the queue.' },
];

export interface ProjectWorkersConcurrency {
  workerPriority?: string;
  guaranteedSessions?: number | null;
  maxSessions: number | null;
  queueOrder?: string;
  canSetQueueOrder?: boolean;
  /** How long a session waits before it goes ahead of the project's order. */
  overdueMinutes?: number;
  trialWorkers?: number | null;
  reservationsPaused?: boolean;
  reservedByAll?: number;
  /** What the company may run; null when it has no limit. */
  effectiveLimit?: number | null;
  /** What the project runs at most when it has no Max at once of its own. */
  defaultCap?: number | null;
}

function QueueOrderCard({ projectId, concurrency }: { projectId: number; concurrency: ProjectWorkersConcurrency }) {
  const saved = concurrency.queueOrder ?? 'arrival';
  const [value, setValue] = useState(saved);
  const [saving, setSaving] = useState(false);
  const canSet = concurrency.canSetQueueOrder ?? false;
  const dirty = value !== saved;

  const save = () =>
    new Promise<boolean>((resolve) => {
      setSaving(true);
      router.patch(
        companyProjectSettingsPath(projectId),
        { project: { queueOrder: value } },
        {
          preserveScroll: true,
          onSuccess: () => resolve(true),
          onError: () => {
            notifications.show({ message: 'Failed to save the queue order', color: 'red' });
            resolve(false);
          },
          onFinish: () => setSaving(false),
        },
      );
    });

  useUnsavedChanges({ dirty, saving, onSave: save });

  return (
    <Card p={20} withBorder radius={10} component="section" aria-labelledby="queue-order-heading">
      <Title order={2} fz={16} fw={600} id="queue-order-heading">
        Queue order
      </Title>
      <Text size="xs" c="var(--app-text-secondary)" mt={6} lh={1.5}>
        Which of this project&rsquo;s waiting sessions gets the next worker the project receives.
      </Text>
      <Radio.Group value={value} onChange={setValue} mt={14} aria-labelledby="queue-order-heading">
        <Stack gap={8}>
          {QUEUE_ORDERS.map((order) => (
            <Radio.Card
              key={order.value}
              value={order.value}
              disabled={!canSet}
              radius={8}
              className={classes.orderCard}
              aria-label={order.label}
            >
              <Group wrap="nowrap" align="flex-start" gap={12}>
                <Radio.Indicator mt={3} disabled={!canSet} />
                <Box>
                  <Group gap={6} wrap="wrap">
                    <Text size="sm" fw={600}>
                      {order.label}
                    </Text>
                    {order.recommended && <StatusBadge tone="success">Recommended</StatusBadge>}
                  </Group>
                  <Text size="xs" c="var(--app-text-secondary)" mt={3} lh={1.45}>
                    {order.description}
                  </Text>
                </Box>
              </Group>
            </Radio.Card>
          ))}
        </Stack>
      </Radio.Group>
      <Text size="xs" c="var(--app-text-tertiary)" mt={14} lh={1.5}>
        Always ahead of the order: a session a person is waiting for, a session someone moved to the top, and any
        session waiting longer than {concurrency.overdueMinutes ?? 60} minutes.
      </Text>
      {canSet && (
        <Box mt={14}>
          <Button size="xs" disabled={!dirty} loading={saving} onClick={() => void save()}>
            Save
          </Button>
        </Box>
      )}
    </Card>
  );
}

function Tile({ label, value }: { label: string; value: string }) {
  return (
    <div className={classes.tile}>
      <Text component="dt" size="xs" c="var(--app-text-tertiary)">
        {label}
      </Text>
      <Text component="dd" m={0} mt={4} fz={15} fw={600}>
        {value}
      </Text>
    </div>
  );
}

function HowItGetsWorkersCard({ concurrency }: { concurrency: ProjectWorkersConcurrency }) {
  const unlimited = concurrency.effectiveLimit === null;
  const emptyMax = unlimited ? String(concurrency.defaultCap ?? '') : 'All of the company’s workers';
  return (
    <Card p={20} withBorder radius={10} component="section" aria-labelledby="project-workers-heading">
      <Group justify="space-between" align="baseline" wrap="wrap" gap={8}>
        <Title order={2} fz={16} fw={600} id="project-workers-heading">
          How this project gets workers
        </Title>
        <Anchor component={Link} href={companyWorkersPath()} size="sm" fw={600}>
          Open the Workers page →
        </Anchor>
      </Group>
      <SimpleGrid component="dl" cols={{ base: 1, sm: 3 }} spacing={12} mt={14} mb={0}>
        <Tile label="Priority" value={PRIORITY_LABEL[concurrency.workerPriority ?? 'normal']} />
        <Tile label="Guaranteed workers" value={String(concurrency.guaranteedSessions ?? 'None')} />
        <Tile label="Max at once" value={String(concurrency.maxSessions ?? emptyMax)} />
      </SimpleGrid>
      {unlimited && (
        <Text size="xs" c="var(--app-text-tertiary)" mt={10}>
          Your company has no worker limit, so priority and guaranteed workers have no effect: the project runs up to
          its Max at once.
        </Text>
      )}
      {concurrency.trialWorkers != null && (
        <Text size="xs" c="var(--app-text-tertiary)" mt={10}>
          The free trial runs one worker until a card is added.
        </Text>
      )}
      {concurrency.reservationsPaused && concurrency.effectiveLimit != null && (
        <Box mt={10}>
          <ReservationsPausedAlert
            reserved={concurrency.reservedByAll ?? 0}
            workers={concurrency.effectiveLimit}
            split
          />
        </Box>
      )}
      <Text size="xs" c="var(--app-text-tertiary)" mt={14}>
        Set by your company admin on the Workers page.
      </Text>
    </Card>
  );
}

/** Where we host: the project's queue order, and how the company admin set it to get workers. */
export function ProjectWorkersSection({
  projectId,
  concurrency,
}: {
  projectId: number;
  concurrency: ProjectWorkersConcurrency;
}) {
  return (
    <>
      <QueueOrderCard projectId={projectId} concurrency={concurrency} />
      <HowItGetsWorkersCard concurrency={concurrency} />
    </>
  );
}
