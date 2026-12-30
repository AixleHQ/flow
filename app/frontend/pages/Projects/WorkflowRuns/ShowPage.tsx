import { Head, Link, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Button, Group, Loader, Modal, Stack, Text, Textarea, TextInput } from '@mantine/core';
import {
  IconAlertTriangle,
  IconDownload,
  IconEyeOff,
  IconFile,
  IconFold,
  IconFoldDown,
  IconPlayerStop,
  IconTrash,
  IconUpload,
  IconWorld,
  IconWorldOff,
} from '@tabler/icons-react';
import { formatDistanceToNow } from 'date-fns';
import { useCallback, useMemo, useState } from 'react';

import type StepRun from 'types/generated/StepRun';
import type WorkflowRun from 'types/generated/WorkflowRun';
import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

import { apiMutate } from 'shared/lib/apiFetch';
import { useCanWrite } from 'shared/lib/hooks/useCanWrite';
import { useElapsedTimer } from 'shared/lib/hooks/useElapsedTimer';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { type AdmissionWait, admissionWaitLine } from 'shared/lib/launchStatus';
import { useProductTour } from 'shared/lib/productTour';
import { runOwnerLabel } from 'shared/lib/runOwner';
import { costColor, formatCost, formatDuration, formatFileSize, formatTokens } from 'shared/lib/sessionFormat';
import { restoreDaysLeft, restoreSession } from 'shared/lib/sessionRestore';
import { RunsOnBadge } from 'shared/resources/runners/runnerChoice';
import { useRunsOnMeta } from 'shared/resources/runners/useRunsOnMeta';
import {
  apiV1ProjectWorkflowRunWorkflowRunAssetPath,
  companyProjectPath,
  companyProjectTaskPath,
  exportAllApiV1ProjectWorkflowRunWorkflowRunAssetsPath,
  exportApiV1ProjectWorkflowRunWorkflowRunAssetPath,
  finishApiV1TerminalSessionPath,
  suspendApiV1TerminalSessionPath,
  shareApiV1ProjectWorkflowRunWorkflowRunAssetPath,
} from 'shared/routes';
import {
  agentLabel,
  ConsoleFrame,
  DetailHeader,
  LiveTerminal,
  SessionCard,
  SuspendSessionModal,
  TabBar,
  type SessionCardData,
} from 'shared/ui/sessions';

import { persistentProjectLayoutNoPadding, setPageLayout } from '../ProjectLayout';

import classes from './ShowPage.module.css';
import { SkippedSessions } from './SkippedSessions';

// ── Types ──────────────────────────────────────────

type Props = {
  project: { id: number; name: string };
  run: WorkflowRun;
  assets: WorkflowRunAsset[];
  cableStream: string;
  /** Why each queued session waits, where we host; absent from a page an older pod served. */
  admissionWaits?: (AdmissionWait & { sessionId: number })[];
};

const ACTIVE_STATES = new Set(['pending', 'queued', 'running', 'paused']);

const RUN_STATE_LABELS: Record<string, string> = {
  completed: 'Completed',
  queued: 'Queued',
  running: 'Running',
  paused: 'Paused',
  failed: 'Failed',
  cancelled: 'Cancelled',
  pending: 'Pending',
};

function stepTitle(stepRun: StepRun, index: number) {
  return stepRun.stepName ?? `Step ${stepRun.stepPosition ?? index + 1}`;
}

/** A draft numbers its versions on its own, so its v2 is not the live workflow's v2. */
function versionLabel(number: number, draftTest: boolean) {
  return draftTest ? `draft v${number}` : `v${number}`;
}

/** Sessions inside a run are numbered; their checklist items are the steps. */
function toCardData(
  stepRun: StepRun,
  index: number,
  draftTest: boolean,
  wait: AdmissionWait | undefined,
): SessionCardData {
  return {
    id: stepRun.id,
    ordinal:
      stepRun.workflowVersionNumber === null
        ? `Session ${index + 1}`
        : `Session ${index + 1} · ${versionLabel(stepRun.workflowVersionNumber, draftTest)}`,
    title: stepTitle(stepRun, index),
    state: stepRun.terminalSessionState === 'queued' ? 'queued' : stepRun.state,
    terminalSessionId: stepRun.terminalSessionId,
    agentType: stepRun.agentType ?? null,
    totalTokens: stepRun.totalTokens,
    costCents: stepRun.costCents,
    startedAt: stepRun.executionStartedAt,
    completedAt: stepRun.completedAt,
    excerpt: stepRun.stepNote ?? stepRun.initialPrompt ?? null,
    prompt: stepRun.initialPrompt ?? null,
    note: stepRun.stepNote,
    errorMessage: stepRun.errorMessage,
    skipReason: stepRun.skipReason,
    waiting: admissionWaitLine(wait),
    steps: stepRun.subStepRuns.map((ss) => ({
      id: ss.id,
      label: ss.subStepName ?? `Step #${ss.id}`,
      state: ss.state ?? 'pending',
    })),
  };
}

type SessionListEntry =
  { kind: 'card'; step: StepRun; index: number } | { kind: 'skipped'; steps: { step: StepRun; index: number }[] };

// A step skipped before it opened a session has nothing to show but its reason.
function groupSkippedSessions(steps: StepRun[]): SessionListEntry[] {
  const entries: SessionListEntry[] = [];
  steps.forEach((step, index) => {
    if (step.state !== 'skipped' || step.terminalSessionId !== null) {
      entries.push({ kind: 'card', step, index });
      return;
    }
    const last = entries[entries.length - 1];
    if (last?.kind === 'skipped') last.steps.push({ step, index });
    else entries.push({ kind: 'skipped', steps: [{ step, index }] });
  });
  return entries;
}

// The step stays running until the workflow advances past it, so its console
// outlives the session it shows.
const ENDING_SESSION_STATES = new Set(['finishing', 'finished', 'failed', 'cancelled']);

function isSessionEnding(step: StepRun) {
  return step.terminalSessionState !== undefined && ENDING_SESSION_STATES.has(step.terminalSessionState);
}

/** One live step's terminal; it shows its own "connecting…" state, so several load independently. */
function StepConsole({ step, label, ownerName }: { step: StepRun; label: string; ownerName: string | null }) {
  return (
    <ConsoleFrame className={classes.console} label={label} live>
      {step.websocketUrl ? (
        <LiveTerminal url={step.websocketUrl} uploadUrl={step.uploadUrl} />
      ) : step.liveViewPrivate ? (
        <div className={classes.terminalPlaceholder}>
          <IconEyeOff size={28} />
          <Text size="sm" fw={500}>
            Live view is private
          </Text>
          <Text size="sm" c="dimmed" ta="center" maw={360}>
            {ownerName ?? 'The owner of this session'} doesn&apos;t show running sessions to project members. They can
            turn on &ldquo;Show my active sessions&rdquo; in their profile.
          </Text>
        </div>
      ) : (
        <div className={classes.terminalPlaceholder}>
          <Loader size="md" />
          <Text size="sm" c="dimmed">
            {isSessionEnding(step) ? 'Session finishing…' : 'Session starting…'}
          </Text>
        </div>
      )}
    </ConsoleFrame>
  );
}

const WorkflowRunShowPage = () => {
  const { project, run, assets, cableStream, admissionWaits } = usePage<Props>().props;
  const waitBySession = new Map((admissionWaits ?? []).map((wait) => [wait.sessionId, wait]));

  const isActive = ACTIVE_STATES.has(run.state);
  const isTerminal = run.state === 'completed' || run.state === 'failed' || run.state === 'cancelled';
  // Steering a run — cancel it, approve / retry / skip a step — belongs to
  // whoever started it, plus company admins (WorkflowRunsPolicy). Everyone else
  // still watches the whole run; they get told whose it is instead of buttons
  // that would bounce them straight back with a flash.
  const canControl = run.controllableByViewer;
  const notYoursNote = `Started by ${run.userName ?? 'someone else'} — only they or a company admin can control this run.`;
  const now = useElapsedTimer(isActive);
  const canWrite = useCanWrite();
  const runsOnMeta = useRunsOnMeta(run.runner, run.runnerId, project.id);

  const [tab, setTab] = useState<'sessions' | 'assets'>('sessions');
  const [skipStepId, setSkipStepId] = useState<number | null>(null);
  const [skipReason, setSkipReason] = useState('');
  const [suspendSessionId, setSuspendSessionId] = useState<number | null>(null);
  const [actionLoading, setActionLoading] = useState(false);
  const [promoteOpen, setPromoteOpen] = useState<{ assetId: number | null; name: string } | null>(null);
  const [promoteFolder, setPromoteFolder] = useState('');
  const [promoteLoading, setPromoteLoading] = useState(false);
  const [deleteAsset, setDeleteAsset] = useState<{ id: number; name: string } | null>(null);
  const [deleteLoading, setDeleteLoading] = useState(false);
  const { active: tourActive } = useProductTour();
  const [showConsoles, setShowConsoles] = useState(false);
  // Each card owns its open state; a new `revision` remounts them all in the chosen one.
  const [bulkOpen, setBulkOpen] = useState<{ open: boolean; revision: number } | null>(null);
  const setAllOpen = (open: boolean) => setBulkOpen((prev) => ({ open, revision: (prev?.revision ?? 0) + 1 }));

  useInertiaCableStream(cableStream, { only: ['run', 'assets'], enabled: !isTerminal });

  const basePath = companyProjectPath(project.id);
  const workflowName = run.workflowName ?? 'Workflow run';
  const runPath = `${basePath}/workflow_runs/${run.id}`;

  const sortedSteps = useMemo(
    () => [...run.stepRuns].sort((a, b) => (a.stepPosition ?? 0) - (b.stepPosition ?? 0)),
    [run.stepRuns],
  );

  // A DAG run can have several steps producing output at once — every one of
  // them gets its own console and action bar, not just whichever the old
  // single-"current step" model happened to pick.
  const liveSteps = useMemo(() => sortedSteps.filter((s) => s.state === 'running'), [sortedSteps]);

  const failedSteps = useMemo(() => sortedSteps.filter((s) => s.state === 'failed'), [sortedSteps]);
  // The run waits on a suspended step until someone restores its session, or skips it.
  const suspendedSteps = useMemo(() => sortedSteps.filter((s) => s.state === 'suspended'), [sortedSteps]);
  const failedStep = failedSteps[0] ?? null;
  const skippedCount = sortedSteps.filter((s) => s.state === 'skipped').length;

  const post = useCallback((path: string, data: Parameters<typeof router.post>[1] = {}) => {
    setActionLoading(true);
    router.post(path, data, { preserveScroll: true, onFinish: () => setActionLoading(false) });
  }, []);

  const handleFinishSession = useCallback(async (sessionId: number) => {
    setActionLoading(true);
    try {
      if (await apiMutate(finishApiV1TerminalSessionPath(sessionId), { method: 'POST' }))
        router.reload({ only: ['run'] });
    } finally {
      setActionLoading(false);
    }
  }, []);

  const handleSuspendSession = useCallback(async (sessionId: number) => {
    setActionLoading(true);
    try {
      const suspended = await apiMutate(
        suspendApiV1TerminalSessionPath(sessionId),
        { method: 'POST' },
        'The session could not be suspended',
      );
      if (suspended) router.reload({ only: ['run'] });
    } finally {
      setActionLoading(false);
      setSuspendSessionId(null);
    }
  }, []);

  const handleRestoreStep = useCallback(
    async (sessionId: number) => {
      setActionLoading(true);
      if (!(await restoreSession(sessionId, () => runPath))) setActionLoading(false);
    },
    [runPath],
  );

  const handlePromote = useCallback(async () => {
    if (!promoteOpen) return;
    setPromoteLoading(true);
    try {
      const url = promoteOpen.assetId
        ? exportApiV1ProjectWorkflowRunWorkflowRunAssetPath(project.id, run.id, promoteOpen.assetId)
        : exportAllApiV1ProjectWorkflowRunWorkflowRunAssetsPath(project.id, run.id);
      const exported = await apiMutate(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ folder: promoteFolder || null }),
      });
      if (exported) router.reload({ only: ['assets'] });
    } finally {
      setPromoteLoading(false);
      setPromoteOpen(null);
      setPromoteFolder('');
    }
  }, [project.id, run.id, promoteOpen, promoteFolder]);

  const handleDelete = useCallback(async () => {
    if (!deleteAsset) return;
    setDeleteLoading(true);
    try {
      const deleted = await apiMutate(
        apiV1ProjectWorkflowRunWorkflowRunAssetPath(project.id, run.id, deleteAsset.id),
        { method: 'DELETE' },
        'The file was not deleted',
      );
      if (deleted) router.reload({ only: ['assets'] });
    } finally {
      setDeleteLoading(false);
      setDeleteAsset(null);
    }
  }, [project.id, run.id, deleteAsset]);

  const handleUnshare = useCallback(
    async (assetId: number) => {
      const unshared = await apiMutate(shareApiV1ProjectWorkflowRunWorkflowRunAssetPath(project.id, run.id, assetId), {
        method: 'DELETE',
      });
      if (unshared) router.reload({ only: ['assets'] });
    },
    [project.id, run.id],
  );

  const stepIsInteractive = useCallback(
    (step: StepRun) => run.mode === 'interactive' || (run.mode === 'mixed' && !step.allowNonInteractive),
    [run.mode],
  );
  const canFinishSession = useCallback(
    (step: StepRun) => step.state === 'running' && !!step.terminalSessionId && stepIsInteractive(step),
    [stepIsInteractive],
  );

  // Failed runs swap "Started" for where they stopped — the one fact you open a
  // failed run to learn.
  const stats = [
    {
      label: 'Sessions',
      value: `${run.stepsCompleted}/${run.stepsTotal}${skippedCount > 0 ? ` · ${skippedCount} skipped` : ''}`,
      hint: 'Each step of the workflow runs as a session: an agent at work in its own container. Finished out of all.',
    },
    { label: 'Duration', value: formatDuration(run.executionStartedAt, run.completedAt, run.state, now) },
    { label: 'Cost', value: formatCost(run.costCents), color: costColor(run.costCents) },
    ...(run.workflowVersionNumbers.length > 0
      ? [
          {
            label: run.draftTest ? 'Draft version' : 'Workflow version',
            value: run.workflowVersionNumbers.map((n) => versionLabel(n, run.draftTest)).join(' → '),
          },
        ]
      : []),
    run.state === 'failed' && failedStep
      ? {
          label: 'Failed at',
          value:
            failedSteps.length > 1
              ? `${failedSteps.length} sessions`
              : `${failedStep.stepName ?? `Session ${failedStep.stepPosition}`}`,
          sans: true,
        }
      : {
          label: 'Started',
          value: formatDistanceToNow(new Date(run.startedAt ?? run.createdAt), { addSuffix: true }),
          sans: true,
        },
  ];

  const liveStepIds = useMemo(() => new Set(liveSteps.map((s) => s.id)), [liveSteps]);

  // Every step runs on the run's runner (DESIGN.md §3.3): there is no step-level runner.
  const sessionCards = groupSkippedSessions(sortedSteps).map((entry) =>
    entry.kind === 'skipped' ? (
      <SkippedSessions
        key={`skipped-${entry.steps[0].step.id}-${bulkOpen?.revision ?? 0}`}
        defaultOpen={bulkOpen?.open}
        sessions={entry.steps.map(({ step, index }) => ({
          id: step.id,
          number: index + 1,
          title: stepTitle(step, index),
          reason: step.skipReason,
        }))}
      />
    ) : (
      <SessionCard
        key={`${entry.step.id}-${bulkOpen?.revision ?? 0}`}
        runsOn={<RunsOnBadge runner={entry.step.runner} runnerId={entry.step.runnerId} projectId={project.id} />}
        data={toCardData(
          entry.step,
          entry.index,
          run.draftTest,
          entry.step.terminalSessionId != null ? waitBySession.get(entry.step.terminalSessionId) : undefined,
        )}
        live={isActive && liveStepIds.has(entry.step.id)}
        // On the tour the cards stay folded: the open prompt runs the list far below the screen.
        defaultOpen={
          bulkOpen?.open ??
          (!tourActive && (isActive ? liveStepIds.has(entry.step.id) : isTerminal || entry.step.state === 'failed'))
        }
        sessionHref={entry.step.terminalSessionId ? `${basePath}/sessions/${entry.step.terminalSessionId}` : null}
        earlierSessions={entry.step.sessionIds
          .filter((id) => id !== entry.step.terminalSessionId)
          .reverse()
          .map((id) => ({ id, href: `${basePath}/sessions/${id}` }))}
      />
    ),
  );

  const renderConsoles = () => {
    if (liveSteps.length === 0) return null;

    // A newcomer on the product tour sees what is going on, not the agent's raw terminal.
    if (tourActive && !showConsoles) {
      const step = liveSteps[0];
      return (
        <div className={classes.consoleStack} data-tour="run-console">
          <div className={classes.simpleStatus} role="status">
            <Loader size="xs" />
            <span>
              Session {sortedSteps.indexOf(step) + 1} of {sortedSteps.length}: {step.stepName ?? 'a step'} is at work.
            </span>
            <Button size="xs" variant="subtle" onClick={() => setShowConsoles(true)}>
              Show details
            </Button>
          </div>
        </div>
      );
    }

    return (
      <div className={classes.consoleStack} data-tour="run-console">
        {liveSteps.map((step) => (
          <StepConsole
            key={step.id}
            step={step}
            label={`Session ${sortedSteps.indexOf(step) + 1} · ${step.stepName ?? 'Step'}`}
            ownerName={run.userName ?? null}
          />
        ))}
      </div>
    );
  };

  const renderAssets = () => {
    if (assets.length === 0) {
      return <div className={classes.empty}>No assets yet — they&apos;ll appear here as sessions produce them.</div>;
    }

    return (
      <>
        <div className={classes.paneHead}>
          <span className={classes.paneCount}>
            {assets.length} {assets.length === 1 ? 'file' : 'files'}
          </span>
          <Button
            size="xs"
            variant="light"
            leftSection={<IconUpload size={14} />}
            onClick={() => setPromoteOpen({ assetId: null, name: 'All artifacts' })}
          >
            Promote all to project
          </Button>
        </div>
        {assets.map((asset) => (
          <div className={classes.assetRow} key={asset.id}>
            <IconFile size={17} color="var(--app-text-tertiary)" />
            <div className={classes.assetMeta}>
              <div className={classes.assetName}>{asset.name}</div>
              <div className={classes.assetSub}>
                {asset.contentType ?? 'unknown type'}
                {asset.fileSize ? ` · ${formatFileSize(asset.fileSize)}` : ''}
                {asset.stepName ? ` · ${asset.stepName}` : ''}
              </div>
            </div>
            <div className={classes.assetActions}>
              {asset.shareUrl && (
                <Button
                  size="xs"
                  variant="default"
                  component="a"
                  href={asset.shareUrl}
                  target="_blank"
                  rel="noreferrer"
                  leftSection={<IconWorld size={12} />}
                >
                  Public link
                </Button>
              )}
              {asset.shareUrl && canWrite && (
                <Button
                  size="xs"
                  variant="default"
                  leftSection={<IconWorldOff size={12} />}
                  onClick={() => void handleUnshare(asset.id)}
                >
                  Stop sharing
                </Button>
              )}
              {asset.downloadUrl && (
                <Button
                  size="xs"
                  variant="default"
                  component="a"
                  href={asset.downloadUrl}
                  target="_blank"
                  leftSection={<IconDownload size={12} />}
                >
                  Download
                </Button>
              )}
              <Button
                size="xs"
                variant="default"
                onClick={() => setPromoteOpen({ assetId: asset.id, name: asset.name })}
              >
                Promote
              </Button>
              {canWrite && isTerminal && (
                <Button
                  size="xs"
                  variant="default"
                  color="red"
                  leftSection={<IconTrash size={12} />}
                  onClick={() => setDeleteAsset({ id: asset.id, name: asset.name })}
                >
                  Delete
                </Button>
              )}
            </div>
          </div>
        ))}
      </>
    );
  };

  return (
    <>
      <Head title={`Run #${run.id} — ${project.name}`} />
      <div className={classes.root}>
        <DetailHeader
          crumbs={[
            { label: 'Sessions & Runs', href: `${basePath}/sessions` },
            { label: `${workflowName} · Run #${run.id}` },
          ]}
          title={workflowName}
          state={run.state}
          statusLabel={RUN_STATE_LABELS[run.state]}
          identifier={`Run #${run.id}`}
          description={run.workflowDescription}
          agentType={run.agentType}
          userName={runOwnerLabel(run.teamName, run.userName)}
          mode={run.mode}
          extraMeta={[
            ...taskMeta(run.task, project.id),
            ...draftTestMeta(run.draftTest),
            ...chatOriginMeta(run.chatOrigin),
            ...runsOnMeta,
          ]}
          stats={stats}
          formatTokenValue={formatTokens}
          actions={
            !isTerminal &&
            (canControl ? (
              <Button
                variant="default"
                leftSection={<IconPlayerStop size={14} />}
                loading={actionLoading}
                onClick={() => post(`${runPath}/cancel`)}
              >
                Cancel run
              </Button>
            ) : (
              <Text size="xs" c="dimmed" maw={280}>
                {notYoursNote}
              </Text>
            ))
          }
          tabs={
            <TabBar
              inline
              aria-label="Run detail"
              value={tab}
              onChange={setTab}
              tabs={[
                { value: 'sessions', label: 'Sessions', count: run.stepsTotal },
                { value: 'assets', label: 'Assets', count: assets.length, dataTour: 'run-assets-tab' },
              ]}
            />
          }
        />

        {run.workflowVersionNumbers.length > 1 && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="yellow"
            title={`The ${run.draftTest ? 'draft' : 'workflow'} was saved while this run was in progress`}
            radius={0}
          >
            <Text size="sm">
              Its sessions launched with different versions (
              {run.workflowVersionNumbers.map((n) => versionLabel(n, run.draftTest)).join(' → ')}): each session ran the
              version saved when it started. Each session card names its version.
            </Text>
          </Alert>
        )}

        {run.authPause && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="yellow"
            title={`Paused: the ${agentLabel(run.authPause.agentType)} login needs renewing`}
            radius={0}
          >
            <Stack gap="xs">
              <Text size="sm">
                A step stopped because its agent&apos;s login was refused. Its session and its work are kept. Sign in
                again and the step continues where it stopped.
              </Text>
              <Group gap="xs">
                <Anchor size="xs" href={`/profile?authenticate=${encodeURIComponent(run.authPause.agentType)}`}>
                  Sign in again
                </Anchor>
              </Group>
            </Stack>
          </Alert>
        )}

        {run.failureReason === 'quota_exceeded' && (
          <Alert
            icon={<IconAlertTriangle size={16} />}
            color="orange"
            title="Workflow stopped: account ran out of credits"
            radius={0}
          >
            <Stack gap="xs">
              <Text size="sm">
                <strong>{run.failedAccountName ?? 'A connected account'}</strong> hit its quota limit. Top up the
                account and re-run, or switch to a different connected account.
              </Text>
              <Group gap="xs">
                <Button
                  size="xs"
                  variant="light"
                  color="orange"
                  loading={actionLoading}
                  onClick={() =>
                    post(`${basePath}/workflow_runs`, {
                      workflowRun: { workflowId: run.workflowId, mode: run.mode },
                    })
                  }
                >
                  Re-run workflow
                </Button>
                <Anchor size="xs" href="/profile">
                  Manage accounts
                </Anchor>
              </Group>
            </Stack>
          </Alert>
        )}

        <div
          className={isActive && tab === 'sessions' ? `${classes.body} ${classes.bodyWide}` : classes.body}
          role="tabpanel"
        >
          {tab === 'assets' ? (
            renderAssets()
          ) : sortedSteps.length === 0 ? (
            <div className={classes.empty}>This run has no sessions yet.</div>
          ) : (
            <>
              {/* Every interactive step gets its own bar — a parallel run can
                  have more than one running at once. */}
              {isActive &&
                liveSteps.filter(canFinishSession).map((step) => (
                  <div className={classes.actionBar} key={step.id}>
                    <span className={classes.actionBarText}>
                      {`"${step.stepName ?? 'This session'}" is running interactively.`}
                    </span>
                    {!canControl && <span className={classes.actionBarText}>{notYoursNote}</span>}
                    {step.suspendable && (
                      <Button
                        variant="default"
                        loading={actionLoading}
                        onClick={() =>
                          step.sessionOwnedByViewer
                            ? handleSuspendSession(step.terminalSessionId!)
                            : setSuspendSessionId(step.terminalSessionId)
                        }
                      >
                        Suspend
                      </Button>
                    )}
                    {canControl && (
                      <Button loading={actionLoading} onClick={() => handleFinishSession(step.terminalSessionId!)}>
                        Finish session
                      </Button>
                    )}
                  </div>
                ))}

              {isActive &&
                suspendedSteps.map((step) => {
                  const days = restoreDaysLeft(step.restoreExpiresAt);
                  return (
                    <div className={classes.actionBar} key={step.id}>
                      <span className={classes.actionBarText}>
                        &quot;{step.stepName ?? 'This session'}&quot; is suspended
                        {days === null ? '' : ` · ${days} ${days === 1 ? 'day' : 'days'} left to restore`}. The run
                        continues once it is restored and finished.
                      </span>
                      {step.restorable && (
                        <Button loading={actionLoading} onClick={() => handleRestoreStep(step.terminalSessionId!)}>
                          Restore
                        </Button>
                      )}
                      {canControl && (
                        <Button variant="subtle" color="gray" onClick={() => setSkipStepId(step.id)}>
                          Skip
                        </Button>
                      )}
                      {!step.restorable && !canControl && <span className={classes.actionBarText}>{notYoursNote}</span>}
                    </div>
                  );
                })}

              {!isActive &&
                failedSteps.map((step) => (
                  <div className={classes.actionBar} key={step.id}>
                    <span className={classes.actionBarText}>&quot;{step.stepName ?? 'A session'}&quot; failed.</span>
                    {canControl ? (
                      <Button
                        variant="default"
                        loading={actionLoading}
                        onClick={() => post(`${runPath}/retry_step`, { step_run_id: step.id })}
                      >
                        Retry session
                      </Button>
                    ) : (
                      <span className={classes.actionBarText}>{notYoursNote}</span>
                    )}
                  </div>
                ))}

              {sessionCards.length > 1 && (
                <Group gap="xs" mb="sm">
                  <Button
                    size="xs"
                    variant="default"
                    leftSection={<IconFold size={14} />}
                    onClick={() => setAllOpen(false)}
                  >
                    Collapse all
                  </Button>
                  <Button
                    size="xs"
                    variant="default"
                    leftSection={<IconFoldDown size={14} />}
                    onClick={() => setAllOpen(true)}
                  >
                    Expand all
                  </Button>
                </Group>
              )}

              {isActive && liveSteps.length > 0 ? (
                <div className={classes.split}>
                  <div className={classes.list} data-tour="run-sessions">
                    {sessionCards}
                  </div>
                  {renderConsoles()}
                </div>
              ) : (
                <div className={classes.list} data-tour="run-sessions">
                  {sessionCards}
                </div>
              )}
            </>
          )}
        </div>
      </div>

      <SuspendSessionModal
        opened={suspendSessionId != null}
        onClose={() => setSuspendSessionId(null)}
        onConfirm={() => handleSuspendSession(suspendSessionId!)}
        loading={actionLoading}
        person={run.userName}
      />

      <Modal opened={skipStepId != null} onClose={() => setSkipStepId(null)} title="Skip session" centered size="sm">
        <Textarea
          label="Reason (optional)"
          value={skipReason}
          onChange={(e) => setSkipReason(e.currentTarget.value)}
          autosize
          minRows={3}
          mb="md"
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setSkipStepId(null)}>
            Cancel
          </Button>
          <Button
            loading={actionLoading}
            onClick={() => {
              post(`${runPath}/skip_step`, { reason: skipReason || null, step_run_id: skipStepId });
              setSkipStepId(null);
              setSkipReason('');
            }}
          >
            Skip session
          </Button>
        </Group>
      </Modal>

      <Modal
        opened={!!promoteOpen}
        onClose={() => setPromoteOpen(null)}
        title={promoteOpen?.assetId ? `Promote "${promoteOpen.name}"` : 'Promote all artifacts'}
        centered
        size="sm"
      >
        <Text size="sm" mb="md">
          This will create project-level assets from workflow artifacts.
        </Text>
        <TextInput
          label="Folder (optional)"
          placeholder="Leave empty for root"
          value={promoteFolder}
          onChange={(e) => setPromoteFolder(e.currentTarget.value)}
          mb="md"
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setPromoteOpen(null)}>
            Cancel
          </Button>
          <Button onClick={handlePromote} loading={promoteLoading}>
            Promote
          </Button>
        </Group>
      </Modal>

      <Modal
        opened={!!deleteAsset}
        onClose={() => setDeleteAsset(null)}
        title={`Delete "${deleteAsset?.name ?? ''}"`}
        centered
        size="sm"
      >
        <Text size="sm" mb="md">
          The file is removed from this run for everyone in the project, and it cannot be brought back. Copies promoted
          to project assets stay, and so does what the agent wrote in its session log.
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setDeleteAsset(null)}>
            Cancel
          </Button>
          <Button color="red" onClick={handleDelete} loading={deleteLoading}>
            Delete
          </Button>
        </Group>
      </Modal>
    </>
  );
};

setPageLayout(WorkflowRunShowPage, persistentProjectLayoutNoPadding);

export default WorkflowRunShowPage;

function taskMeta(task: WorkflowRun['task'], projectId: number) {
  if (!task) return [];
  return [
    {
      label: 'Task',
      value: (
        <Anchor component={Link} href={companyProjectTaskPath(projectId, task.number)} size="xs">
          #{task.number} {task.title}
        </Anchor>
      ),
    },
  ];
}

function draftTestMeta(draftTest: boolean) {
  return draftTest ? [{ label: 'Runs', value: 'the draft — a test run' }] : [];
}

// Where a chat-started run's request came from: the messenger, the conversation,
// who asked, and a link back to their message when the messenger has one.
function chatOriginMeta(origin: WorkflowRun['chatOrigin']) {
  if (!origin) return [];
  const where = [origin.provider, origin.conversation, origin.sender].filter(Boolean).join(' · ');
  return [
    {
      label: 'From',
      value: origin.url ? (
        <Anchor href={origin.url} target="_blank" rel="noreferrer" size="xs">
          {where}
        </Anchor>
      ) : (
        where
      ),
    },
  ];
}
