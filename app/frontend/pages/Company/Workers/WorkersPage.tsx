import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Button, Card, Stack, Table, Text } from '@mantine/core';
import { useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { type AdmissionWait, admissionWaitCause, launchWaitMessage, ordinal, waitedFor } from 'shared/lib/launchStatus';
import { companyProjectSessionPath, companyWorkersMoveToTopPath } from 'shared/routes';
import { type AddWorkers, AddWorkersPrompt, ReservationsPausedAlert } from 'shared/ui';
import { PageHeader } from 'shared/ui/PageHeader';

import { EditProjectWorkersModal, PRIORITY_OPTIONS, type ProjectWorkers } from './EditProjectWorkersModal';

/** A session holding or waiting for a worker. `project` is null for one the viewer cannot open. */
interface SessionRow {
  id: number;
  project: { id: number; name: string } | null;
  sessionId?: number;
  agentType?: string | null;
  workflowName?: string | null;
  stepName?: string | null;
  task?: { number: number; title: string } | null;
  since: string;
}

interface WaitingRow extends SessionRow {
  position: number;
  cause: AdmissionWait['cause'];
  projectMax: number | null;
  /** Whether the viewer may put it first in its own project's queue. */
  canMove: boolean;
}

interface Props {
  waiting: WaitingRow[];
  running: SessionRow[];
  /** What the company may run; null when it has no limit. */
  workers: number | null;
  projects: ProjectWorkers[];
  /** Every project's guarantee added up. */
  guaranteed: number;
  guaranteesPaused: boolean;
  addWorkers: AddWorkers | null;
  canManage: boolean;
  /** Set while the company is on the free trial, which runs one worker whatever is set. */
  trialWorkers: number | null;
  [key: string]: unknown;
}

const ANOTHER_PROJECT = 'Another project';

const priorityLabel = (value: string) => PRIORITY_OPTIONS.find((option) => option.value === value)?.label ?? value;

function Work({ row }: { row: SessionRow }) {
  if (!row.project) return <Text size="sm">—</Text>;
  const what = row.workflowName
    ? [row.workflowName, row.stepName].filter(Boolean).join(' · ')
    : `Session${row.agentType ? ` (${row.agentType})` : ''}`;
  return (
    <Stack gap={0}>
      {row.sessionId ? (
        <Anchor component={Link} href={companyProjectSessionPath(row.project.id, row.sessionId)} size="sm">
          {what}
        </Anchor>
      ) : (
        <Text size="sm">{what}</Text>
      )}
      {row.task && (
        <Text size="xs" c="dimmed">
          #{row.task.number} {row.task.title}
        </Text>
      )}
    </Stack>
  );
}

function Cause({ row, workers }: { row: WaitingRow; workers: number | null }) {
  const text =
    admissionWaitCause({ cause: row.cause, position: row.position, workers, projectMax: row.projectMax }) ??
    launchWaitMessage('queued_for_slot');
  return <Text size="sm">{text}</Text>;
}

const WorkersPage = () => {
  const { waiting, running, workers, projects, guaranteed, guaranteesPaused, addWorkers, canManage, trialWorkers } =
    usePage<Props>().props;
  const [editing, setEditing] = useState<ProjectWorkers | null>(null);
  const all = workers != null ? `All (${workers})` : 'All';

  return (
    <AuthLayout>
      <Head title="Workers" />
      <PageHeader
        title="Workers"
        subtitle="What is waiting for a worker, what each worker is doing, and how your projects get workers."
      />
      <Stack gap="lg">
        <Card withBorder padding="lg">
          <Text fw={600} mb="sm">
            How projects get workers
          </Text>
          <Table verticalSpacing="xs">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>Project</Table.Th>
                <Table.Th>Priority</Table.Th>
                <Table.Th>Guaranteed</Table.Th>
                <Table.Th>Max at once</Table.Th>
                {canManage && <Table.Th />}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {projects.map((project) => (
                <Table.Tr key={project.id}>
                  <Table.Td>{project.name}</Table.Td>
                  <Table.Td>{priorityLabel(project.priority)}</Table.Td>
                  <Table.Td>
                    {project.guaranteedSessions ?? '—'}
                    {project.setBeforeSplit && (
                      <Text size="xs" c="dimmed">
                        set before guaranteed and max were separate
                      </Text>
                    )}
                  </Table.Td>
                  <Table.Td>{project.maxSessions ?? all}</Table.Td>
                  {canManage && (
                    <Table.Td>
                      <Button variant="subtle" size="compact-sm" onClick={() => setEditing(project)}>
                        Edit
                      </Button>
                    </Table.Td>
                  )}
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
          <Text size="xs" c="dimmed" mt="sm">
            {guaranteed > 0
              ? `${guaranteed} ${guaranteed === 1 ? 'worker is' : 'workers are'} guaranteed to projects, the rest shared.`
              : 'No worker is guaranteed to a project: every project shares them.'}
          </Text>
          <Text size="xs" c="dimmed">
            Changes apply to sessions that start after them. A running session keeps its worker.
          </Text>
          {guaranteesPaused && workers != null && (
            <Stack mt="sm">
              <ReservationsPausedAlert reserved={guaranteed} workers={workers} split />
            </Stack>
          )}
        </Card>
        <Card withBorder padding="lg">
          <Text fw={600} mb="sm">
            Waiting
          </Text>
          {waiting.length > 0 && (
            <Stack mb="sm">
              <AddWorkersPrompt prompt={addWorkers} />
            </Stack>
          )}
          {waiting.length === 0 ? (
            <Text size="sm" c="dimmed">
              Nothing is waiting for a worker.
            </Text>
          ) : (
            <Table verticalSpacing="xs">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>Next</Table.Th>
                  <Table.Th>Project</Table.Th>
                  <Table.Th>Work</Table.Th>
                  <Table.Th>Waiting for</Table.Th>
                  <Table.Th>Why</Table.Th>
                  <Table.Th />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {waiting.map((row) => (
                  <Table.Tr key={row.id}>
                    <Table.Td>{ordinal(row.position)}</Table.Td>
                    <Table.Td>{row.project?.name ?? ANOTHER_PROJECT}</Table.Td>
                    <Table.Td>
                      <Work row={row} />
                    </Table.Td>
                    <Table.Td>{waitedFor(row.since)}</Table.Td>
                    <Table.Td>
                      <Cause row={row} workers={workers} />
                    </Table.Td>
                    <Table.Td>
                      {row.canMove && (
                        <Button
                          variant="subtle"
                          size="compact-sm"
                          title="First in its project's queue. Other projects keep their turn."
                          onClick={() => router.post(companyWorkersMoveToTopPath(row.id), {}, { preserveScroll: true })}
                        >
                          Move to top
                        </Button>
                      )}
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
        </Card>

        <Card withBorder padding="lg">
          <Text fw={600} mb="sm">
            Running now
          </Text>
          {running.length === 0 ? (
            <Text size="sm" c="dimmed">
              No session is running.
            </Text>
          ) : (
            <Table verticalSpacing="xs">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>Project</Table.Th>
                  <Table.Th>Work</Table.Th>
                  <Table.Th>Running for</Table.Th>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {running.map((row) => (
                  <Table.Tr key={row.id}>
                    <Table.Td>{row.project?.name ?? ANOTHER_PROJECT}</Table.Td>
                    <Table.Td>
                      <Work row={row} />
                    </Table.Td>
                    <Table.Td>{waitedFor(row.since)}</Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          )}
        </Card>
      </Stack>
      <EditProjectWorkersModal
        project={editing}
        workers={workers}
        trialWorkers={trialWorkers}
        onClose={() => setEditing(null)}
      />
    </AuthLayout>
  );
};

export default WorkersPage;
