import { Head, InfiniteScroll, Link, router } from '@inertiajs/react';
import { Button, Center, Loader, Select, TextInput, Tooltip } from '@mantine/core';
import { useDebouncedCallback } from '@mantine/hooks';
import {
  IconAlertTriangle,
  IconCheckbox,
  IconChevronRight,
  IconExternalLink,
  IconLock,
  IconPlayerPlay,
  IconPlus,
  IconSearch,
} from '@tabler/icons-react';
import { formatDistanceToNow } from 'date-fns';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import type RunListEntry from 'types/generated/RunListEntry';
import type SessionListEntry from 'types/generated/SessionListEntry';

import { phName } from 'shared/lib/analytics';
import { apiFetch } from 'shared/lib/apiFetch';
import { type RowChanges, useCableRowUpdates } from 'shared/lib/hooks/useCableRowUpdates';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { costColor, formatCost, formatDuration, formatTokens } from 'shared/lib/sessionFormat';
import {
  companyProjectSessionPath,
  companyProjectSessionsPath,
  companyProjectTaskPath,
  companyProjectWorkflowRunPath,
  rowsCompanyProjectSessionsPath,
  userPath,
} from 'shared/routes';
import { AGENT_SELECT_OPTIONS } from 'shared/ui/agentRuntimes';
import {
  DateRangeFilter,
  formatListSort,
  isDefaultListSort,
  type ListSort,
  parseListSort,
  SortableHeader,
} from 'shared/ui/list-controls';
import { AgentLogo, agentLabel, ModeTag, RestoreSessionButton, StatusTag } from 'shared/ui/sessions';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { NewSessionDrawer } from './NewSessionDrawer';
import { RunWorkflowDrawer } from './RunWorkflowDrawer';
import classes from './SessionsRunsPage.module.css';

/**
 * One row of the feed. A run carries its step sessions; a session carries the
 * privacy flag that decides whether the row can be opened at all.
 */
export type ListEntry = (SessionListEntry | RunListEntry) & {
  sessionType?: string;
  finishedAt?: string | null;
  viewable?: boolean;
  completedAt?: string | null;
  executionStartedAt?: string | null;
  stepsCompleted?: number;
  stepsTotal?: number;
  sessions?: SessionListEntry[];
};

type ListType = 'all' | 'run' | 'solo';

interface Filters {
  type: ListType;
  search?: string;
  agentType?: string;
  status?: string;
  userId?: string;
  workflowId?: string;
  taskNumber?: string;
}

/** The ransack `q` the list honours: a date range and a sort. */
export interface ListQuery {
  s?: string;
  createdFrom?: string;
  createdUntil?: string;
}

export interface SessionsRunsPageProps {
  project: { id: number; name: string };
  entries: ListEntry[];
  filters: Filters;
  query?: ListQuery;
  total: number;
  userOptions: { id: number; name: string }[];
  workflowOptions?: { id: number; name: string }[];
  taskOptions?: { number: number; title: string }[];
  /** Signed stream the page hands out; it names the sessions and runs that changed. */
  cableStream?: string;
}

const TYPE_TABS: { value: ListType; label: string }[] = [
  { value: 'all', label: 'All' },
  { value: 'run', label: 'Workflow runs' },
  { value: 'solo', label: 'Standalone' },
];

// One vocabulary over two state machines — see SessionsRunsFeed::STATUS_FILTERS.
const STATUS_OPTIONS = [
  { value: 'queued', label: 'Queued' },
  { value: 'running', label: 'Running' },
  { value: 'completed', label: 'Completed' },
  { value: 'failed', label: 'Failed' },
  { value: 'cancelled', label: 'Cancelled' },
  { value: 'suspended', label: 'Suspended' },
  { value: 'pending', label: 'Pending' },
];

// A run's session is never opened straight from the list while it is still
// being provisioned — there is nothing to show yet.
const OPENABLE_SESSION_STATES = new Set([
  'queued',
  'cancelled',
  'ready',
  'finished',
  'failed',
  'finishing',
  'suspended',
  'restored',
]);

const NO_QUERY: ListQuery = {};
const NO_OPTIONS: { id: number; name: string }[] = [];
const NO_TASK_OPTIONS: { number: number; title: string }[] = [];

/** Router params for the list's `q`; the default sort stays out of the URL. */
function listQueryParams({ s, createdFrom, createdUntil }: ListQuery): Record<string, string> | null {
  const q: Record<string, string> = {};
  if (createdFrom) q.created_from = createdFrom;
  if (createdUntil) q.created_until = createdUntil;
  if (s && !isDefaultListSort(parseListSort(s))) q.s = s;
  return Object.keys(q).length > 0 ? q : null;
}

function listNames(names: string[]): string {
  return names.length < 2 ? (names[0] ?? '') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;
}

/** Steps that failed under `on_failure: skip`: the run still ends Completed, so the row says what it dropped. */
function FailedStepsChip({ steps }: { steps: string[] }) {
  const one = steps.length === 1;
  const label = `${steps.length} ${one ? 'step' : 'steps'} failed`;
  const detail = `${listNames(steps)} failed and ${one ? 'was' : 'were'} skipped. The run went on without ${one ? 'it' : 'them'}.`;
  return (
    <Tooltip label={`${label}. ${detail}`} multiline maw={280} withArrow>
      <span className={classes.failedChip} aria-label={`${label}: ${detail}`}>
        <IconAlertTriangle size={11} stroke={2.4} aria-hidden />
        {steps.length}
      </span>
    </Tooltip>
  );
}

function entryKey(entry: ListEntry): string {
  return `${entry.kind}-${entry.id}`;
}

function stateLabel(entry: ListEntry): string {
  if (entry.kind === 'run') {
    return (
      { completed: 'Completed', running: 'Running', failed: 'Failed', cancelled: 'Cancelled', queued: 'Queued' }[
        entry.state
      ] ?? ''
    );
  }
  return (
    {
      queued: 'Queued',
      cancelled: 'Cancelled',
      ready: 'Running',
      running: 'Starting',
      finished: 'Finished',
      failed: 'Failed',
      not_started: 'Pending',
      suspended: 'Suspended',
      restored: 'Restored',
    }[entry.state] ?? ''
  );
}

const SessionsRunsPage = ({
  project,
  entries,
  filters,
  query = NO_QUERY,
  total,
  userOptions,
  workflowOptions = NO_OPTIONS,
  taskOptions = NO_TASK_OPTIONS,
  cableStream,
}: SessionsRunsPageProps) => {
  const { canExecute } = useProjectPermissions();
  const [expanded, setExpanded] = useState<Set<number>>(new Set());
  const [newSessionOpen, setNewSessionOpen] = useState(false);
  const [runWorkflowOpen, setRunWorkflowOpen] = useState(false);
  const [searchValue, setSearchValue] = useState(filters.search ?? '');

  const [entryMap, setEntryMap] = useState<Map<string, ListEntry>>(() => {
    const map = new Map<string, ListEntry>();
    for (const e of entries) map.set(entryKey(e), e);
    return map;
  });

  const prevFiltersRef = useRef<string>('');

  // Sync new InfiniteScroll pages into the map. On filter change, reset the
  // map to the new first page — stale entries from the old filter must not
  // survive a narrowed result set.
  useEffect(() => {
    const filtersKey = JSON.stringify([filters, query]);
    const filtersChanged = filtersKey !== prevFiltersRef.current;
    prevFiltersRef.current = filtersKey;

    setEntryMap((prev) => {
      if (filtersChanged) {
        const map = new Map<string, ListEntry>();
        for (const e of entries) map.set(entryKey(e), e);
        return map;
      }
      const newEntries = entries.filter((e) => !prev.has(entryKey(e)));
      if (newEntries.length === 0) return prev;
      const map = new Map(prev);
      for (const e of newEntries) map.set(entryKey(e), e);
      return map;
    });
  }, [entries, filters, query]);

  const entryMapRef = useRef(entryMap);
  entryMapRef.current = entryMap;

  // A step session lives nested under its run's `sessions`, not as an entry of
  // its own, so its update refreshes the run that carries it.
  const onRowChanges = useCallback(
    async ({ sessionIds, runIds }: RowChanges) => {
      const current = entryMapRef.current;
      const sessionsToFetch = sessionIds.filter((id) => current.has(`session-${id}`));
      const runsToFetch = new Set(runIds.filter((id) => current.has(`run-${id}`)));
      for (const entry of current.values()) {
        if (entry.kind === 'run' && entry.sessions?.some((s) => sessionIds.includes(s.id))) runsToFetch.add(entry.id);
      }
      if (sessionsToFetch.length === 0 && runsToFetch.size === 0) return;

      const response = await apiFetch(
        rowsCompanyProjectSessionsPath(project.id, { session_ids: sessionsToFetch, run_ids: [...runsToFetch] }),
      );
      if (!response.ok) return;
      const { entries: rows } = (await response.json()) as { entries: ListEntry[] };

      setEntryMap((prev) => {
        const map = new Map(prev);
        for (const row of rows) {
          const key = entryKey(row);
          // Same key, same kind: TypeScript cannot follow that through the spread.
          if (map.has(key)) map.set(key, { ...map.get(key)!, ...row } as ListEntry);
        }
        return map;
      });
    },
    [project.id],
  );

  const shownIds = useCallback((): RowChanges => {
    const entries = [...entryMapRef.current.values()];
    return {
      sessionIds: entries.filter((e) => e.kind === 'session').map((e) => e.id),
      runIds: entries.filter((e) => e.kind === 'run').map((e) => e.id),
    };
  }, []);

  useCableRowUpdates(cableStream, onRowChanges, { resyncIds: shownIds });

  const orderedEntries = useMemo(() => Array.from(entryMap.values()), [entryMap]);

  const listUrl = companyProjectSessionsPath(project.id);

  const sort = parseListSort(query.s);

  const navigate = useCallback(
    (next: Partial<Filters>, nextQuery: Partial<ListQuery> = {}) => {
      const merged: Record<string, string | Record<string, string>> = {};
      const combined = { ...filters, ...next };
      for (const [key, value] of Object.entries(combined)) {
        if (value) merged[key.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`)] = String(value);
      }
      const q = listQueryParams({ ...query, ...nextQuery });
      if (q) merged.q = q;
      router.get(listUrl, merged, { preserveState: true, preserveScroll: true });
    },
    [filters, query, listUrl],
  );

  const onSort = useCallback((next: ListSort) => navigate({}, { s: formatListSort(next) }), [navigate]);

  const debouncedSearch = useDebouncedCallback((value: string) => navigate({ search: value }), 350);

  const toggleExpanded = useCallback((id: number) => {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  }, []);

  const hasFilters = !!(
    filters.search ||
    filters.agentType ||
    filters.status ||
    filters.userId ||
    filters.workflowId ||
    filters.taskNumber ||
    query.createdFrom
  );

  // "All" offers both create actions; each filtered tab offers only its own.
  const showRunWorkflow = canExecute && filters.type !== 'solo';
  const showNewSession = canExecute && filters.type !== 'run';

  const userSelectData = useMemo(() => userOptions.map((u) => ({ value: String(u.id), label: u.name })), [userOptions]);
  const workflowSelectData = useMemo(
    () => workflowOptions.map((w) => ({ value: String(w.id), label: w.name })),
    [workflowOptions],
  );
  const taskSelectData = useMemo(
    () => taskOptions.map((t) => ({ value: String(t.number), label: `#${t.number} ${t.title}` })),
    [taskOptions],
  );

  return (
    <>
      <Head title={`Sessions & Runs — ${project.name}`} />

      <header className={classes.head}>
        <div>
          <h1 className={classes.title}>Sessions &amp; Runs</h1>
          <p className={classes.subtitle}>Every agent session and workflow run in this project, in one place.</p>
        </div>
      </header>

      <div className={classes.typebar}>
        <div className={classes.seg} role="tablist" aria-label="Filter by type">
          {TYPE_TABS.map((tab) => (
            <button
              key={tab.value}
              type="button"
              role="tab"
              aria-selected={filters.type === tab.value}
              className={filters.type === tab.value ? `${classes.segButton} ${classes.segButtonOn}` : classes.segButton}
              onClick={() => navigate({ type: tab.value })}
            >
              {tab.label}
            </button>
          ))}
        </div>
        <div className={classes.typebarRight}>
          <span className={classes.count}>
            {total} {total === 1 ? 'entry' : 'entries'}
          </span>
          <div className={classes.actions}>
            {showRunWorkflow && (
              <Button
                {...phName('run_workflow')}
                data-ph-unmask
                variant="light"
                leftSection={<IconPlayerPlay size={14} />}
                onClick={() => setRunWorkflowOpen(true)}
              >
                Run workflow
              </Button>
            )}
            {showNewSession && (
              <Button leftSection={<IconPlus size={14} />} onClick={() => setNewSessionOpen(true)}>
                New Session
              </Button>
            )}
          </div>
        </div>
      </div>

      <div className={classes.filters}>
        <TextInput
          placeholder="Search by name…"
          aria-label="Search by name"
          leftSection={<IconSearch size={14} />}
          value={searchValue}
          w={220}
          onChange={(e) => {
            setSearchValue(e.currentTarget.value);
            debouncedSearch(e.currentTarget.value);
          }}
        />
        <Select
          placeholder="Agent"
          aria-label="Filter by agent"
          data={AGENT_SELECT_OPTIONS}
          value={filters.agentType ?? null}
          onChange={(v) => navigate({ agentType: v ?? undefined })}
          clearable
          w={140}
        />
        <Select
          placeholder="Status"
          aria-label="Filter by status"
          data={STATUS_OPTIONS}
          value={filters.status ?? null}
          onChange={(v) => navigate({ status: v ?? undefined })}
          clearable
          w={140}
        />
        <Select
          placeholder="User"
          aria-label="Filter by user"
          data={userSelectData}
          value={filters.userId ?? null}
          onChange={(v) => navigate({ userId: v ?? undefined })}
          clearable
          searchable
          w={160}
        />
        {workflowSelectData.length > 0 && filters.type !== 'solo' && (
          <Select
            placeholder="Workflow"
            aria-label="Filter by workflow"
            data={workflowSelectData}
            value={filters.workflowId ?? null}
            onChange={(v) => navigate({ workflowId: v ?? undefined })}
            clearable
            searchable
            w={180}
          />
        )}
        {taskSelectData.length > 0 && filters.type !== 'solo' && (
          <Select
            placeholder="Task"
            aria-label="Filter by task"
            data={taskSelectData}
            value={filters.taskNumber ?? null}
            onChange={(v) => navigate({ taskNumber: v ?? undefined })}
            clearable
            searchable
            w={180}
            comboboxProps={{ width: 360, position: 'bottom-end' }}
          />
        )}
        <DateRangeFilter
          from={query.createdFrom}
          until={query.createdUntil}
          onChange={(createdFrom, createdUntil) => navigate({}, { createdFrom, createdUntil })}
        />
      </div>

      {entries.length === 0 ? (
        <div className={classes.empty}>
          {hasFilters ? 'No sessions match these filters.' : 'Nothing has run in this project yet.'}
        </div>
      ) : (
        <InfiniteScroll
          data="entries"
          loading={() => (
            <Center py="md">
              <Loader size="sm" />
            </Center>
          )}
        >
          <div className={classes.tableWrap} data-tour="sessions-list">
            <div className={classes.table}>
              <div className={classes.thead}>
                <span />
                <span>Status</span>
                <span>Name</span>
                <span>Agent</span>
                <span>User</span>
                <span className={classes.right}>
                  <SortableHeader label="Tokens" field="total_tokens" sort={sort} onSort={onSort} />
                </span>
                <span className={classes.right}>
                  <SortableHeader label="Cost" field="cost_cents" sort={sort} onSort={onSort} />
                </span>
                <span className={classes.right}>
                  <SortableHeader label="Duration" field="duration_seconds" sort={sort} onSort={onSort} />
                </span>
                <span style={{ paddingLeft: 24 }}>
                  <SortableHeader label="Started" field="created_at" sort={sort} onSort={onSort} />
                </span>
                <span />
              </div>
              {orderedEntries.map((entry) => (
                <EntryRow
                  key={`${entry.kind}-${entry.id}`}
                  entry={entry}
                  projectId={project.id}
                  expanded={expanded.has(entry.id)}
                  onToggle={toggleExpanded}
                />
              ))}
            </div>
          </div>
        </InfiniteScroll>
      )}

      <NewSessionDrawer projectId={project.id} opened={newSessionOpen} onClose={() => setNewSessionOpen(false)} />
      <RunWorkflowDrawer projectId={project.id} opened={runWorkflowOpen} onClose={() => setRunWorkflowOpen(false)} />
    </>
  );
};

function EntryRow({
  entry,
  projectId,
  expanded,
  onToggle,
}: {
  entry: ListEntry;
  projectId: number;
  expanded: boolean;
  onToggle: (id: number) => void;
}) {
  const isRun = entry.kind === 'run';
  const href = isRun
    ? companyProjectWorkflowRunPath(projectId, entry.id)
    : companyProjectSessionPath(projectId, entry.id);
  const openable = isRun || (entry.viewable !== false && OPENABLE_SESSION_STATES.has(entry.state));
  const childSessions = entry.sessions ?? [];
  const finishedAt = isRun ? entry.completedAt : entry.finishedAt;
  const executionStartedAt = isRun ? entry.executionStartedAt : entry.startedAt;
  const teamName = 'teamName' in entry ? entry.teamName : null;
  const task = 'task' in entry ? entry.task : null;
  const failedSteps = 'failedSkippedSteps' in entry ? entry.failedSkippedSteps : [];

  return (
    <>
      <div
        className={openable ? classes.row : `${classes.row} ${classes.rowStatic}`}
        onClick={openable ? () => router.visit(href) : undefined}
        role={openable ? 'link' : undefined}
        tabIndex={openable ? 0 : undefined}
        onKeyDown={
          openable
            ? (e) => {
                if (e.key === 'Enter') router.visit(href);
              }
            : undefined
        }
      >
        {isRun && childSessions.length > 0 ? (
          <button
            type="button"
            className={expanded ? `${classes.caret} ${classes.caretOpen}` : classes.caret}
            aria-expanded={expanded}
            aria-label={expanded ? `Collapse ${entry.name}` : `Expand ${entry.name}`}
            onClick={(e) => {
              e.stopPropagation();
              onToggle(entry.id);
            }}
          >
            <IconChevronRight size={15} />
          </button>
        ) : (
          <span />
        )}

        <div className={classes.statusCell}>
          <StatusTag state={entry.state}>{stateLabel(entry) || undefined}</StatusTag>
          {failedSteps.length > 0 && <FailedStepsChip steps={failedSteps} />}
        </div>

        <div className={classes.name}>
          <div className={classes.nameTitle}>{entry.name}</div>
          <div className={classes.nameSub}>
            #{entry.id}
            <span className={classes.nameSubSep}>·</span>
            {isRun ? 'Run' : 'Standalone session'}
            {isRun && (
              <>
                <span className={classes.nameSubSep}>·</span>
                {entry.stepsCompleted}/{entry.stepsTotal} {entry.stepsTotal === 1 ? 'session' : 'sessions'}
              </>
            )}
            {task && (
              <>
                <span className={classes.nameSubSep}>·</span>
                <Link
                  href={companyProjectTaskPath(projectId, task.number)}
                  className={classes.taskLink}
                  aria-label={`Task #${task.number} ${task.title}`}
                  title={`#${task.number} ${task.title}`}
                  onClick={(e) => e.stopPropagation()}
                >
                  <IconCheckbox size={12} aria-hidden />#{task.number}
                  <span className={classes.taskTitle}>{task.title}</span>
                </Link>
              </>
            )}
          </div>
        </div>

        <div className={classes.agent}>
          <AgentLogo agentType={entry.agentType} size={18} />
          <span className={classes.agentLabel}>{agentLabel(entry.agentType)}</span>
          <ModeTag mode={entry.mode} />
        </div>

        <span className={classes.user}>
          {teamName && <>{teamName} → </>}
          {entry.userName && entry.userId != null ? (
            <Link href={userPath(entry.userId)} className={classes.userLink} onClick={(e) => e.stopPropagation()}>
              {entry.userName}
            </Link>
          ) : (
            // A run whose user was deleted keeps its "Deleted user" name, unlinked.
            (entry.userName ?? '—')
          )}
        </span>
        <span className={`${classes.num} ${classes.right}`}>{formatTokens(entry.totalTokens)}</span>
        <span className={`${classes.num} ${classes.right}`} style={{ color: costColor(entry.costCents) }}>
          {formatCost(entry.costCents)}
        </span>
        <span className={`${classes.num} ${classes.right}`}>
          {formatDuration(executionStartedAt, finishedAt, entry.state)}
        </span>
        <span className={classes.ago}>
          {formatDistanceToNow(new Date(entry.startedAt ?? entry.createdAt), { addSuffix: true })}
        </span>

        {!isRun && 'restorable' in entry && entry.restorable ? (
          <RestoreSessionButton sessionId={entry.id} restoreExpiresAt={entry.restoreExpiresAt} />
        ) : openable ? (
          <Tooltip label={isRun ? 'Open run' : 'Open session'}>
            <Link
              href={href}
              className={classes.link}
              aria-label={`Open ${isRun ? 'run' : 'session'} #${entry.id}`}
              onClick={(e) => e.stopPropagation()}
            >
              <IconExternalLink size={15} />
            </Link>
          </Tooltip>
        ) : (
          <Tooltip label={`${entry.userName ?? 'The owner'} keeps this session private`}>
            <span className={classes.link}>
              <IconLock size={15} aria-label={`Session #${entry.id} is private`} />
            </span>
          </Tooltip>
        )}
      </div>

      {isRun && expanded && childSessions.length > 0 && (
        <div className={classes.subRows}>
          {childSessions.map((child) => {
            const childHref = companyProjectSessionPath(projectId, child.id);
            const childOpenable = OPENABLE_SESSION_STATES.has(child.state);
            return (
              <div
                key={child.id}
                className={classes.subRow}
                onClick={childOpenable ? () => router.visit(childHref) : undefined}
              >
                <span />
                <StatusTag state={child.state}>{stateLabel(child) || undefined}</StatusTag>
                <div className={classes.name}>
                  <div className={classes.nameTitle}>{child.name}</div>
                </div>
                <div className={classes.agent}>
                  <AgentLogo agentType={child.agentType} size={16} />
                  <span className={classes.agentLabel}>{agentLabel(child.agentType)}</span>
                </div>
                <span />
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>
                  {formatTokens(child.totalTokens)}
                </span>
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>{formatCost(child.costCents)}</span>
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>
                  {formatDuration(child.startedAt, child.finishedAt, child.state)}
                </span>
                <span />
                {childOpenable ? (
                  <Link
                    href={childHref}
                    className={classes.link}
                    aria-label={`Open session #${child.id}`}
                    onClick={(e) => e.stopPropagation()}
                  >
                    <IconExternalLink size={15} />
                  </Link>
                ) : (
                  <span />
                )}
              </div>
            );
          })}
        </div>
      )}
    </>
  );
}

setPageLayout(SessionsRunsPage, persistentProjectLayout);

export default SessionsRunsPage;
