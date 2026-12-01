import { Link, router } from '@inertiajs/react';
import { Anchor, Button, Code, Group, Modal, Stack, Table, Text } from '@mantine/core';
import { useEffect, useState } from 'react';

import type { Runner, RunnerEnvironment } from '@/types/generated';

import { formatDateTime } from 'shared/lib/formatDate';
import { companyProjectSessionPath, companySessionPath } from 'shared/routes';
import { StatusBadge } from 'shared/ui/StatusBadge';

import type { RunnerPaths } from './runnerConfig';

/** How often the page asks for the environments again, as the machines of a `manual` runner do. */
export const ENVIRONMENTS_REFRESH_MS = 15_000;

type DisplayState = RunnerEnvironment['state'] | 'busy';

/** An `idle` environment that holds a session reads as `busy`, as a machine reads `online`. */
const displayState = (environment: RunnerEnvironment): DisplayState =>
  environment.state === 'idle' && environment.busy ? 'busy' : environment.state;

const STATE_HINT: Record<DisplayState, string> = {
  provisioning: 'Creating the workspace and installing the runner on it',
  booting: 'Waiting for the runner on the workspace to check in',
  idle: 'Connected, no session',
  busy: 'Running a session',
  failed: 'Taken out of rotation; its workspace is deleted',
  tearing_down: 'Deleting the workspace',
  gone: 'The workspace is deleted',
};

const sessionPath = (environment: RunnerEnvironment): string | null => {
  if (environment.sessionId === null) return null;
  return environment.sessionProjectId === null
    ? companySessionPath(environment.sessionId)
    : companyProjectSessionPath(environment.sessionProjectId, environment.sessionId);
};

type Action = 'rebuild' | 'revoke';

interface RunnerEnvironmentsProps {
  environments: RunnerEnvironment[];
  runner: Pick<Runner, 'id'>;
  paths: Pick<RunnerPaths, 'revokeMachine' | 'rebuildMachine'>;
  /** Who may press Rebuild and Revoke: the policy that guards update and revoke. */
  canManage: boolean;
  /** What the runner's type can do (`capabilities.rebuildable`): without it there is no Rebuild. */
  rebuildable: boolean;
}

/**
 * The environments of a `coder` runner (runner-coder.md §12): a workspace each, made for a session
 * and deleted after it. The page asks again every ENVIRONMENTS_REFRESH_MS while the tab is visible,
 * as the states change on their own. Rebuild and Revoke both delete the workspace; Revoke also
 * ends the session the environment holds, so Rebuild is offered on an environment with no session.
 */
export function RunnerEnvironments({ environments, runner, paths, canManage, rebuildable }: RunnerEnvironmentsProps) {
  const [confirming, setConfirming] = useState<{ action: Action; environment: RunnerEnvironment } | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    const timer = window.setInterval(() => {
      if (!document.hidden) router.reload({ only: ['runner', 'environments'] });
    }, ENVIRONMENTS_REFRESH_MS);
    return () => window.clearInterval(timer);
  }, []);

  const run = () => {
    if (!confirming) return;
    const { action, environment } = confirming;
    const path = action === 'rebuild' ? paths.rebuildMachine : paths.revokeMachine;
    setBusy(true);
    router.post(
      path(runner.id, environment.id),
      {},
      {
        preserveScroll: true,
        onFinish: () => {
          setBusy(false);
          setConfirming(null);
        },
      },
    );
  };

  if (environments.length === 0) {
    return (
      <Text fz="sm" c="dimmed">
        No environment yet. A session that runs on this runner gets a workspace of its own.
      </Text>
    );
  }

  const name = confirming?.environment.key ?? '';

  return (
    <>
      <Table withTableBorder verticalSpacing="xs" aria-label="Environments">
        <Table.Thead>
          <Table.Tr>
            <Table.Th>Environment</Table.Th>
            <Table.Th>State</Table.Th>
            <Table.Th>Session</Table.Th>
            <Table.Th>Last heard</Table.Th>
            <Table.Th>Version</Table.Th>
            {canManage && <Table.Th aria-label="Actions" />}
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {environments.map((environment) => {
            const state = displayState(environment);
            const path = sessionPath(environment);
            return (
              <Table.Tr key={environment.id}>
                <Table.Td>
                  <Stack gap={2} align="flex-start">
                    <Code fz="xs">{environment.key}</Code>
                    {environment.workspaceUrl && (
                      <Anchor href={environment.workspaceUrl} target="_blank" rel="noopener noreferrer" fz="xs">
                        Open workspace in Coder
                      </Anchor>
                    )}
                  </Stack>
                </Table.Td>
                <Table.Td>
                  <Stack gap={2} align="flex-start">
                    <StatusBadge state={state} />
                    <Text fz="xs" c="dimmed">
                      {environment.stateReason ?? STATE_HINT[state]}
                    </Text>
                  </Stack>
                </Table.Td>
                <Table.Td>
                  {path ? (
                    <Anchor component={Link} href={path} fz="sm">
                      Session {environment.sessionId}
                    </Anchor>
                  ) : (
                    <Text fz="sm">—</Text>
                  )}
                </Table.Td>
                <Table.Td>
                  <Text fz="sm">
                    {environment.lastHeartbeatAt ? formatDateTime(environment.lastHeartbeatAt) : 'Never'}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Text fz="sm">{environment.runnerVersion ?? '—'}</Text>
                </Table.Td>
                {canManage && (
                  <Table.Td>
                    <Group gap="xs" wrap="nowrap">
                      {rebuildable && !environment.busy && state !== 'gone' && state !== 'tearing_down' && (
                        <Button
                          size="xs"
                          variant="default"
                          onClick={() => setConfirming({ action: 'rebuild', environment })}
                        >
                          Rebuild
                        </Button>
                      )}
                      {state !== 'gone' && (
                        <Button
                          size="xs"
                          variant="default"
                          color="red"
                          onClick={() => setConfirming({ action: 'revoke', environment })}
                        >
                          Revoke
                        </Button>
                      )}
                    </Group>
                  </Table.Td>
                )}
              </Table.Tr>
            );
          })}
        </Table.Tbody>
      </Table>
      <Modal
        opened={confirming !== null}
        onClose={() => setConfirming(null)}
        title={confirming?.action === 'rebuild' ? 'Rebuild environment' : 'Revoke environment'}
        size="sm"
        centered
      >
        <Text fz="sm" c="dimmed" mb="md">
          {confirming?.action === 'rebuild'
            ? `${name} is replaced: its workspace is deleted, and the next session gets a new one.`
            : `${name} stops working for good: its credentials are revoked and its workspace is deleted. The session it holds, if any, ends now.`}
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setConfirming(null)} disabled={busy}>
            Cancel
          </Button>
          <Button color="red" onClick={run} loading={busy}>
            {confirming?.action === 'rebuild' ? 'Rebuild' : 'Revoke'}
          </Button>
        </Group>
      </Modal>
    </>
  );
}
