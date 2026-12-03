import { Link } from '@inertiajs/react';
import { Anchor, Group, Table, Text } from '@mantine/core';

import type { Runner } from '@/types/generated';

import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { lastSeen, runnerTypeTitle } from './runnerCopy';

/** A runner's status pill with the reason the server recorded for it, if any. */
export function RunnerStatus({ runner }: { runner: Pick<Runner, 'status' | 'statusReason'> }) {
  return (
    <Group gap={8} wrap="nowrap">
      <StatusBadge state={runner.status} />
      {runner.statusReason && (
        <Text fz="sm" c="dimmed" lineClamp={1}>
          {runner.statusReason}
        </Text>
      )}
    </Group>
  );
}

/**
 * What the busy/total column counts: a `manual` runner's machines, a provisioned runner's
 * environments (runner-coder.md §12), or both on a list that has the two kinds.
 */
export function countsHeading(runners: Pick<Runner, 'capabilities'>[]): string {
  const provisioned = runners.filter((runner) => runner.capabilities.provisionable).length;
  if (provisioned === 0) return 'Machines busy/total';
  return provisioned === runners.length ? 'Environments busy/total' : 'Machines / environments busy/total';
}

export function RunnersTable({ runners, pathFor }: { runners: Runner[]; pathFor: (runner: Runner) => string }) {
  return (
    <ResourceTableShell>
      <Table verticalSpacing="sm" horizontalSpacing="md">
        <Table.Thead>
          <Table.Tr>
            <ResourceTh>Name</ResourceTh>
            <ResourceTh>Type</ResourceTh>
            <ResourceTh>Status</ResourceTh>
            <ResourceTh>{countsHeading(runners)}</ResourceTh>
            <ResourceTh>Last seen</ResourceTh>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {runners.map((runner) => (
            <Table.Tr key={runner.id}>
              <Table.Td>
                <Group gap={8} wrap="nowrap">
                  <Anchor component={Link} href={pathFor(runner)} fz="sm" fw={500}>
                    {runner.name}
                  </Anchor>
                  {!!runner.machines?.idle && (
                    <Text fz="xs" c="dimmed">
                      {runner.machines.idle} idle
                    </Text>
                  )}
                </Group>
              </Table.Td>
              <Table.Td>
                <Text fz="sm">{runnerTypeTitle(runner.runnerType)}</Text>
              </Table.Td>
              <Table.Td>
                <RunnerStatus runner={runner} />
              </Table.Td>
              <Table.Td>
                <Text fz="sm">{runner.machines ? `${runner.machines.busy}/${runner.machines.total}` : '—'}</Text>
              </Table.Td>
              <Table.Td>
                <Text fz="sm" c="dimmed">
                  {lastSeen(runner)}
                </Text>
              </Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </ResourceTableShell>
  );
}
