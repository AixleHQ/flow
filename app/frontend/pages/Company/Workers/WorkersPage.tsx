import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Button, Card, Group, Stack, Table, Text, Title } from '@mantine/core';
import { IconPlayerPause } from '@tabler/icons-react';
import { type ReactNode, useEffect, useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import {
  type AdmissionWait,
  admissionWaitCause,
  launchWaitMessage,
  shortWait,
  waitedFor,
} from 'shared/lib/launchStatus';
import {
  companyProjectSessionPath,
  companySettingsPath,
  companyWorkersMoveToTopPath,
  companyWorkersSuspendPath,
} from 'shared/routes';
import { type AddWorkers, AddWorkersPrompt, StatusBadge } from 'shared/ui';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTh } from 'shared/ui/ResourceTable';
import { SuspendSessionModal } from 'shared/ui/sessions';

import { type ProjectWorkers, ProjectWorkersCard } from './ProjectWorkersCard';
import { priorityLabel } from './workerPriority';
import classes from './WorkersPage.module.css';

/** A session holding or waiting for a worker. `project` is null for one the viewer cannot open. */
interface SessionRow {
  id: number;
  project: { id: number; name: string } | null;
  sessionId?: number;
  /** Opened by a person, who waits for it. */
  agentSession?: boolean;
  /** Whose session it is, named for a project the viewer cannot open too: whom to ask about it. */
  person?: string | null;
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

interface RunningRow extends SessionRow {
  mine: boolean;
  /** Interactive, and the viewer's own or in the viewer's company to run. */
  canSuspend: boolean;
  pageAgent: boolean;
  /** Suspended already; it keeps the worker until its files are saved. */
  suspending: boolean;
}

/** Whether a session's person has its terminal open, and when they were last active in it. */
interface TerminalPresence {
  id: number;
  open: boolean;
  activeAt: string | null;
}

interface Props {
  waiting: WaitingRow[];
  running: RunningRow[];
  /** Of the sessions the viewer may suspend; arrives after the page, and lacks any that did not answer. */
  terminalPresence?: TerminalPresence[];
  /** What the company may run; null when it has no limit. */
  workers: number | null;
  /** What a project with no Max at once of its own runs at most. */
  defaultMax: number;
  projectWorkers: ProjectWorkers[];
  /** Every project's guarantee added up. */
  guaranteed: number;
  guaranteesPaused: boolean;
  addWorkers: AddWorkers | null;
  /** How long a session waits before its project goes ahead whatever the priorities. */
  overdueMinutes: number;
  canManage: boolean;
  /** Set while the company is on the free trial, which runs one worker whatever is set. */
  trialWorkers: number | null;
  [key: string]: unknown;
}

const ANOTHER_PROJECT = 'Another project';
const SUSPENDING_POLL_MS = 5000;

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

function CardHead({ id, title, aside }: { id: string; title: ReactNode; aside?: ReactNode }) {
  return (
    <Group justify="space-between" align="baseline" wrap="wrap" gap={8} px={16} pt={14} pb={10}>
      <Title order={2} fz={16} fw={600} id={id}>
        {title}
      </Title>
      {aside && (
        <Text size="xs" c="var(--app-text-tertiary)">
          {aside}
        </Text>
      )}
    </Group>
  );
}

function Work({ row }: { row: SessionRow }) {
  if (!row.project) return <Text size="sm">—</Text>;
  const what = row.workflowName
    ? [row.workflowName, row.stepName].filter(Boolean).join(' › ')
    : row.agentSession
      ? 'Agent session'
      : 'Session';
  if (!row.sessionId) return <Text size="sm">{what}</Text>;
  return (
    <Anchor component={Link} href={companyProjectSessionPath(row.project.id, row.sessionId)} size="sm">
      {what}
    </Anchor>
  );
}

function Task({ row }: { row: SessionRow }) {
  if (row.task) return <Text size="sm">{`#${row.task.number} ${row.task.title}`}</Text>;
  return (
    <Text size="sm" c="var(--app-text-tertiary)">
      {row.project && row.workflowName ? 'Started by hand' : '—'}
    </Text>
  );
}

function Why({ row, workers }: { row: WaitingRow; workers: number | null }) {
  const cause =
    admissionWaitCause({ cause: row.cause, position: row.position, workers, projectMax: row.projectMax }) ??
    launchWaitMessage('queued_for_slot');
  if (!row.agentSession) {
    return (
      <Text size="xs" c="var(--app-text-tertiary)">
        {cause}
      </Text>
    );
  }
  return (
    <>
      <StatusBadge tone="info" tt="none">
        A person is waiting
      </StatusBadge>
      <Text size="xs" c="var(--app-text-tertiary)" mt={4}>
        {cause}
      </Text>
    </>
  );
}

function WaitingCard({
  waiting,
  workers,
  projects,
  overdueMinutes,
}: Pick<Props, 'waiting' | 'workers' | 'overdueMinutes'> & { projects: ProjectWorkers[] }) {
  if (waiting.length === 0) {
    return (
      <Card withBorder padding={16} radius={10} component="section" aria-labelledby="waiting-heading">
        <Group gap={12} align="center" wrap="wrap">
          <Title order={2} fz={16} fw={600} id="waiting-heading">
            Waiting
          </Title>
          <Text size="sm" c="var(--app-text-secondary)">
            Nothing is waiting for a worker.
          </Text>
        </Group>
      </Card>
    );
  }

  const priorityOf = new Map(projects.map((project) => [project.id, priorityLabel(project.priority)]));

  return (
    <Card withBorder padding={0} radius={10} component="section" aria-labelledby="waiting-heading">
      <CardHead
        id="waiting-heading"
        title={
          <>
            Waiting{' '}
            <StatusBadge tone="warning" ml={6}>
              {waiting.length}
            </StatusBadge>
          </>
        }
        aside={`Next worker goes to: a person waiting → waited over ${overdueMinutes} min → priority → longest wait`}
      />
      <Table.ScrollContainer minWidth={960}>
        <Table horizontalSpacing={14} verticalSpacing={11}>
          <Table.Thead>
            <Table.Tr>
              <ResourceTh>Next</ResourceTh>
              <ResourceTh>Project</ResourceTh>
              <ResourceTh>Person</ResourceTh>
              <ResourceTh>Workflow › step</ResourceTh>
              <ResourceTh>Task</ResourceTh>
              <ResourceTh>Waiting</ResourceTh>
              <ResourceTh>Why</ResourceTh>
              <Table.Th />
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {waiting.map((row) => (
              <Table.Tr key={row.id}>
                <Table.Td className={`${classes.cell} ${classes.next}`}>{row.position}</Table.Td>
                <Table.Td className={classes.cell}>
                  <Text size="sm">{row.project?.name ?? ANOTHER_PROJECT}</Text>
                  {row.project && priorityOf.has(row.project.id) && (
                    <Text size="xs" c="var(--app-text-tertiary)">
                      {priorityOf.get(row.project.id)}
                    </Text>
                  )}
                </Table.Td>
                <Table.Td className={classes.cell}>{row.person ?? '—'}</Table.Td>
                <Table.Td className={classes.cell}>
                  <Work row={row} />
                </Table.Td>
                <Table.Td className={classes.cell}>
                  <Task row={row} />
                </Table.Td>
                <Table.Td className={classes.cell}>{shortWait(row.since)}</Table.Td>
                <Table.Td className={classes.cell}>
                  <Why row={row} workers={workers} />
                </Table.Td>
                <Table.Td className={classes.cell} ta="right">
                  {row.canMove && (
                    <Button
                      variant="default"
                      size="compact-xs"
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
      </Table.ScrollContainer>
    </Card>
  );
}

function Presence({ presence }: { presence: TerminalPresence | undefined }) {
  if (!presence) return null;
  return (
    <Text size="xs" c="var(--app-text-tertiary)" title="In the session's terminal. Work in its IDE does not show here.">
      {presence.open && presence.activeAt ? `Active ${shortWait(presence.activeAt)} ago` : 'Terminal closed'}
    </Text>
  );
}

function RunningCard({ running, terminalPresence = [] }: Pick<Props, 'running' | 'terminalPresence'>) {
  const [asking, setAsking] = useState<RunningRow | null>(null);
  const [askOpened, setAskOpened] = useState(false);
  const [sending, setSending] = useState(false);
  const suspending = running.some((row) => row.suspending);
  const presenceOf = new Map(terminalPresence.map((presence) => [presence.id, presence]));

  useEffect(() => {
    if (!suspending) return undefined;
    const timer = setInterval(() => router.reload({ only: ['running', 'waiting', 'addWorkers'] }), SUSPENDING_POLL_MS);
    return () => clearInterval(timer);
  }, [suspending]);

  const suspend = (row: RunningRow) => {
    setSending(true);
    router.post(
      companyWorkersSuspendPath(row.id),
      {},
      {
        preserveScroll: true,
        onFinish: () => {
          setSending(false);
          setAskOpened(false);
        },
      },
    );
  };
  const ask = (row: RunningRow) => {
    setAsking(row);
    setAskOpened(true);
  };

  return (
    <Card withBorder padding={0} radius={10} component="section" aria-labelledby="running-heading">
      <CardHead id="running-heading" title="Running now" aside="What each busy worker is doing" />
      {running.length === 0 ? (
        <Text size="sm" c="var(--app-text-secondary)" px={16} pb={14}>
          No session is running.
        </Text>
      ) : (
        <Table.ScrollContainer minWidth={860}>
          <Table horizontalSpacing={14} verticalSpacing={11}>
            <Table.Thead>
              <Table.Tr>
                <ResourceTh>Project</ResourceTh>
                <ResourceTh>Person</ResourceTh>
                <ResourceTh>Workflow › step</ResourceTh>
                <ResourceTh>Task</ResourceTh>
                <ResourceTh>Running for</ResourceTh>
                <Table.Th />
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {running.map((row) => (
                <Table.Tr key={row.id}>
                  <Table.Td className={classes.cell}>
                    <span className={classes.dot} aria-hidden />
                    {row.project?.name ?? ANOTHER_PROJECT}
                  </Table.Td>
                  <Table.Td className={classes.cell}>{row.person ?? '—'}</Table.Td>
                  <Table.Td className={classes.cell}>
                    <Work row={row} />
                  </Table.Td>
                  <Table.Td className={classes.cell}>
                    <Task row={row} />
                  </Table.Td>
                  <Table.Td className={classes.cell}>
                    {shortWait(row.since)}
                    {row.canSuspend && <Presence presence={presenceOf.get(row.id)} />}
                  </Table.Td>
                  <Table.Td className={classes.cell} ta="right">
                    {row.suspending ? (
                      <Text size="xs" c="var(--app-text-tertiary)">
                        Suspending…
                      </Text>
                    ) : (
                      row.canSuspend && (
                        <Button
                          variant="default"
                          size="compact-xs"
                          title="Frees the worker. The session's files and conversation are kept."
                          loading={sending && !askOpened}
                          onClick={() => (row.mine ? suspend(row) : ask(row))}
                        >
                          Suspend
                        </Button>
                      )
                    )}
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      )}
      <SuspendSessionModal
        opened={askOpened}
        onClose={() => setAskOpened(false)}
        onConfirm={() => asking && suspend(asking)}
        loading={sending}
        person={asking?.person}
        pageAgent={asking?.pageAgent}
      />
    </Card>
  );
}

function GuaranteesPaused({ guaranteed, workers, change }: { guaranteed: number; workers: number; change: ReactNode }) {
  return (
    <section role="status" aria-label="Guarantees paused" className={classes.paused}>
      <IconPlayerPause size={18} color="var(--app-warning-fg)" style={{ marginTop: 2, flex: 'none' }} aria-hidden />
      <div className={classes.pausedText}>
        <Text size="sm" fw={600} c="var(--app-warning-fg)">
          Guarantees are paused: they add up to {guaranteed}, the company has {workers}.
        </Text>
        <Text size="xs" c="var(--app-text-secondary)" mt={4} lh={1.5}>
          Until they fit again, every project shares {workers === 1 ? 'the one worker' : `the ${workers} workers`} by
          priority, each still up to its Max. The numbers are kept: raise the workers or lower a guarantee and they
          apply again.
        </Text>
      </div>
      {change}
    </section>
  );
}

const WorkersPage = () => {
  const {
    waiting,
    running,
    workers,
    defaultMax,
    projectWorkers,
    guaranteed,
    guaranteesPaused,
    addWorkers,
    overdueMinutes,
    canManage,
    trialWorkers,
    terminalPresence,
  } = usePage<Props>().props;

  const changeWorkers = canManage && (
    <Button variant="default" size="xs" component={Link} href={companySettingsPath({ focus: 'workers' })}>
      Change workers
    </Button>
  );
  const longest = waiting.reduce<string | null>(
    (oldest, row) => (!oldest || row.since < oldest ? row.since : oldest),
    null,
  );
  const busy = admissionWaitCause({ cause: 'company_full', position: 0, workers, projectMax: null });
  const promptDetail =
    longest &&
    [
      busy && `${busy}.`,
      `${plural(waiting.length, 'session is', 'sessions are')} waiting, the longest for ${waitedFor(longest)}.`,
    ]
      .filter(Boolean)
      .join(' ');

  return (
    <AuthLayout>
      <Head title="Workers" />
      <PageHeader
        title="Workers"
        subtitle={
          workers != null
            ? `Your company runs ${plural(workers, 'worker', 'workers')}. Each runs one session at a time, and projects share them as set below.`
            : 'Your company has no worker limit. Each worker runs one session at a time, and each project runs as many as its Max at once allows.'
        }
        actions={changeWorkers}
      />
      <Stack gap={20}>
        {waiting.length > 0 && <AddWorkersPrompt prompt={addWorkers} detail={promptDetail} />}
        {guaranteesPaused && workers != null && (
          <GuaranteesPaused guaranteed={guaranteed} workers={workers} change={changeWorkers} />
        )}
        <ProjectWorkersCard
          key={JSON.stringify(projectWorkers)}
          projects={projectWorkers}
          workers={workers}
          defaultMax={defaultMax}
          guaranteed={guaranteed}
          guaranteesPaused={guaranteesPaused}
          canManage={canManage}
          trialWorkers={trialWorkers}
        />
        <WaitingCard waiting={waiting} workers={workers} projects={projectWorkers} overdueMinutes={overdueMinutes} />
        <RunningCard running={running} terminalPresence={terminalPresence} />
      </Stack>
    </AuthLayout>
  );
};

export default WorkersPage;
