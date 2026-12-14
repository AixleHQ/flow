import { Link, router } from '@inertiajs/react';
import {
  Alert,
  Anchor,
  Badge,
  Button,
  Code,
  Group,
  List,
  Modal,
  Paper,
  SimpleGrid,
  Stack,
  Table,
  Text,
  Title,
} from '@mantine/core';
import { IconAlertTriangle, IconArrowLeft } from '@tabler/icons-react';
import { useState, type ReactNode } from 'react';

import type { Runner, RunnerEnvironment, RunnerMachine } from '@/types/generated';

import { formatDateTime } from 'shared/lib/formatDate';
import { PageHeader } from 'shared/ui/PageHeader';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { AddMachine } from './AddMachine';
import { FieldLabel } from './FieldLabel';
import {
  accessWideners,
  executionMode,
  hostAgentSudo,
  humanize,
  setKeys,
  type RunnerPaths,
  type RunnerTypeOption,
} from './runnerConfig';
import {
  DEFAULT_REUSE_POLICY,
  EXECUTION_MODE_COPY,
  HOST_GUARANTEE_NOTES,
  HOST_SUDO_COPY,
  idleWhileDisabled,
  lastSeen,
  REUSE_POLICY_COPY,
  runnerTypeTitle,
  SCRUB_NOTES,
  SCRUB_PAGE_WARNINGS,
} from './runnerCopy';
import { RunnerEnvironments } from './RunnerEnvironments';
import { RunnerFormModal } from './RunnerFormModal';
import { RunnerMachines } from './RunnerMachines';

interface RunnerDetailsProps {
  runner: Runner;
  /** The runner's machines, read-only; empty for a runner that is not `manual`. */
  machines: RunnerMachine[];
  /** The runner's environments, read-only; empty for a runner whose machines an operator registers. */
  environments: RunnerEnvironment[];
  runnerTypes: RunnerTypeOption[];
  canManage: boolean;
  paths: RunnerPaths;
  /** Where "back" goes, and what it is called. */
  backLabel: string;
}

const HEALTH_STATES: Runner['status'][] = ['pending', 'connected', 'degraded', 'unreachable'];

type Confirming = 'revoke' | 'delete' | null;

const formatValue = (value: unknown): string => (typeof value === 'string' ? value : JSON.stringify(value));

function Fact({ label, children }: { label: string; children: ReactNode }) {
  return (
    <Stack gap={2}>
      <Text fz={12} fw={600} c="dimmed" tt="uppercase" style={{ letterSpacing: 0.5 }}>
        {label}
      </Text>
      <Text component="div" fz="sm">
        {children}
      </Text>
    </Stack>
  );
}

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Paper withBorder radius="md" p="lg">
      <Title order={2} fz="md" fw={600} mb="md">
        {title}
      </Title>
      {children}
    </Paper>
  );
}

export function RunnerDetails({
  runner,
  machines,
  environments,
  runnerTypes,
  canManage,
  paths,
  backLabel,
}: RunnerDetailsProps) {
  const [editing, setEditing] = useState(false);
  const [confirming, setConfirming] = useState<Confirming>(null);
  const [busy, setBusy] = useState(false);

  const option = runnerTypes.find((t) => t.runnerType === runner.runnerType);
  const keys = setKeys(runner.config, option?.configSchema ?? {});
  const wideners = accessWideners(runner.config);
  const mode = runner.runnerType === 'coder' ? executionMode(runner.config) : null;
  const scrubExplanations = SCRUB_NOTES.filter((note) => !SCRUB_PAGE_WARNINGS.includes(note));
  const reuseHint =
    [
      REUSE_POLICY_COPY[runner.runnerType]?.[runner.reusePolicy],
      ...(runner.runnerType === 'manual' ? scrubExplanations : []),
    ]
      .filter(Boolean)
      .join(' ') || undefined;
  const idleCount = (environments ?? []).filter(
    (environment) => environment.state === 'idle' && !environment.busy,
  ).length;

  const lifecycle = (path: string) => {
    setBusy(true);
    router.post(path, {}, { preserveScroll: true, onFinish: () => setBusy(false) });
  };

  const confirm = () => {
    setBusy(true);
    const options = {
      preserveScroll: true,
      onFinish: () => {
        setBusy(false);
        setConfirming(null);
      },
    };
    if (confirming === 'delete') router.delete(paths.runner(runner.id), options);
    else router.post(paths.revoke(runner.id), {}, options);
  };

  const actions = canManage && (
    <Group gap="xs">
      {/* A revoked runner has no credentials left to give a machine (runner_revoked). */}
      {runner.runnerType === 'manual' && runner.status !== 'revoked' && <AddMachine runner={runner} paths={paths} />}
      {/* Revoke is final (RunnerStateMachine), so a revoked runner has nothing left to edit. */}
      {option && runner.status !== 'revoked' && (
        <Button variant="default" onClick={() => setEditing(true)}>
          Edit
        </Button>
      )}
      {HEALTH_STATES.includes(runner.status) && (
        <Button variant="default" onClick={() => lifecycle(paths.disable(runner.id))} disabled={busy}>
          Disable
        </Button>
      )}
      {runner.status === 'disabled' && (
        <Button variant="default" onClick={() => lifecycle(paths.enable(runner.id))} disabled={busy}>
          Enable
        </Button>
      )}
      {runner.status !== 'revoked' && (
        <Button variant="default" color="red" onClick={() => setConfirming('revoke')} disabled={busy}>
          Revoke
        </Button>
      )}
      <Button color="red" variant="light" onClick={() => setConfirming('delete')} disabled={busy}>
        Delete
      </Button>
    </Group>
  );

  return (
    <Stack gap="lg">
      <Anchor component={Link} href={paths.list} fz="sm">
        <Group gap={4} component="span">
          <IconArrowLeft size={14} />
          {backLabel}
        </Group>
      </Anchor>

      <PageHeader
        title={runner.name}
        meta={
          <>
            <Badge variant="default">{runnerTypeTitle(runner.runnerType)}</Badge>
            <StatusBadge state={runner.status} />
          </>
        }
        subtitle={runner.statusReason ?? undefined}
        actions={actions}
        mb={0}
      />

      <Section title="Overview">
        <SimpleGrid cols={{ base: 1, sm: 3 }} spacing="lg">
          <Fact label="Type">{runnerTypeTitle(runner.runnerType)}</Fact>
          <Fact label="Status">
            {humanize(runner.status)}
            {runner.statusReason ? `: ${runner.statusReason}` : ''}
          </Fact>
          <Fact label="Scope">{runner.scope === 'company' ? 'Company' : 'This project'}</Fact>
          {runner.runnerType === 'coder' && (
            <Fact label="Coder integration">{runner.integration?.name ?? 'Removed'}</Fact>
          )}
          {mode && (
            <Fact label="Execution mode">
              <FieldLabel hint={EXECUTION_MODE_COPY[mode].description}>{humanize(mode)}</FieldLabel>
            </Fact>
          )}
          {mode === 'host' && (
            <Fact label="Agent sudo">
              <FieldLabel hint={HOST_SUDO_COPY.description}>{hostAgentSudo(runner.config) ? 'On' : 'Off'}</FieldLabel>
            </Fact>
          )}
          <Fact label="Created by">{runner.createdByName ?? 'Deleted user'}</Fact>
          <Fact label="Created">{formatDateTime(runner.createdAt)}</Fact>
          <Fact label="Last seen">{lastSeen(runner)}</Fact>
        </SimpleGrid>
      </Section>

      {runner.runnerType === 'manual' && (
        <Section title="Machines">
          <RunnerMachines
            machines={machines}
            runner={runner}
            paths={paths}
            canManage={canManage && runner.status !== 'revoked'}
          />
        </Section>
      )}

      {runner.runnerType === 'coder' && (
        <Section title="Environments">
          {runner.status === 'disabled' && idleCount > 0 && (
            <Text fz="sm" c="dimmed" mb="sm">
              {idleWhileDisabled(idleCount)}
            </Text>
          )}
          <RunnerEnvironments
            environments={environments ?? []}
            runner={runner}
            paths={paths}
            canManage={canManage && runner.status !== 'revoked'}
          />
        </Section>
      )}

      <Section title="Limits">
        <SimpleGrid cols={{ base: 1, sm: 3 }} spacing="lg">
          <Fact label="Max concurrency">{runner.maxConcurrency}</Fact>
          <Fact label="Max environments">
            {runner.maxEnvironments ??
              (option?.capabilities.provisionable ? 'Same as max concurrency' : 'One per machine')}
          </Fact>
          <Fact label="Reuse policy">
            <FieldLabel hint={reuseHint}>
              {humanize(runner.reusePolicy)}
              {runner.reusePolicy === DEFAULT_REUSE_POLICY[runner.runnerType] ? ' (default)' : ''}
            </FieldLabel>
          </Fact>
        </SimpleGrid>
        {runner.runnerType === 'manual' && (
          <Stack gap={4} mt="md">
            {SCRUB_PAGE_WARNINGS.map((note) => (
              <Text key={note} fz="xs" c="dimmed">
                {note}
              </Text>
            ))}
          </Stack>
        )}
      </Section>

      {mode === 'host' && (
        <Alert
          color="orange"
          variant="light"
          icon={<IconAlertTriangle size={16} />}
          title="The agent runs on the workspace’s machine"
        >
          <Stack gap={2}>
            {HOST_GUARANTEE_NOTES.map((note) => (
              <Text key={note} fz="sm">
                {note}
              </Text>
            ))}
          </Stack>
        </Alert>
      )}

      <Section title="Capabilities">
        <Group gap="xs">
          {Object.entries(runner.capabilities).map(([name, enabled]) => (
            <Badge key={name} variant="default" color={enabled ? 'green' : 'gray'}>
              {humanize(name)}: {enabled ? 'yes' : 'no'}
            </Badge>
          ))}
        </Group>
      </Section>

      <Section title="Configuration">
        <Stack gap="md">
          {wideners.length > 0 && (
            <Alert
              color="orange"
              variant="light"
              icon={<IconAlertTriangle size={16} />}
              title="These options widen what the agent can touch on the machine"
            >
              <List size="sm" spacing={2}>
                {wideners.map((item) => (
                  <List.Item key={item}>{item}</List.Item>
                ))}
              </List>
            </Alert>
          )}
          {keys.length === 0 ? (
            <Text fz="sm" c="dimmed">
              Nothing set: every setting uses its default.
            </Text>
          ) : (
            <>
              <Table withTableBorder verticalSpacing="xs">
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>Setting</Table.Th>
                    <Table.Th>Value</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {keys.map(([key, value]) => (
                    <Table.Tr key={key}>
                      <Table.Td>
                        <Code>{key}</Code>
                      </Table.Td>
                      <Table.Td>
                        <Code style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>{formatValue(value)}</Code>
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
              <Text fz="sm" c="dimmed">
                Everything else uses its default.
              </Text>
            </>
          )}
        </Stack>
      </Section>

      {canManage && option && runner.status !== 'revoked' && (
        <RunnerFormModal
          opened={editing}
          onClose={() => setEditing(false)}
          runnerTypes={runnerTypes}
          paths={paths}
          runner={runner}
        />
      )}

      <Modal
        opened={confirming !== null}
        onClose={() => setConfirming(null)}
        title={confirming === 'delete' ? 'Delete runner' : 'Revoke runner'}
        size="sm"
        centered
      >
        <Text fz="sm" c="dimmed" mb="md">
          {confirming === 'delete'
            ? `${runner.name} is revoked and removed from the list. Workflows and past sessions keep its name.`
            : `${runner.name} stops accepting sessions for good. A revoked runner cannot be enabled again.`}
          {runner.runnerType === 'coder' && ' Its workspaces are deleted.'}
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setConfirming(null)} disabled={busy}>
            Cancel
          </Button>
          <Button color="red" onClick={confirm} loading={busy}>
            {confirming === 'delete' ? 'Delete' : 'Revoke'}
          </Button>
        </Group>
      </Modal>
    </Stack>
  );
}
