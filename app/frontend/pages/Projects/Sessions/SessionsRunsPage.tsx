import { Head, InfiniteScroll, router } from '@inertiajs/react';
import { Button, Center, Loader, Select, TextInput } from '@mantine/core';
import { useDebouncedCallback } from '@mantine/hooks';
import { IconPlayerPlay, IconPlus, IconSearch } from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import { phName } from 'shared/lib/analytics';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { companyProjectSessionsPath } from 'shared/routes';
import { AGENT_SELECT_OPTIONS } from 'shared/ui/agentRuntimes';
import {
  DateRangeFilter,
  formatListSort,
  isDefaultListSort,
  type ListSort,
  parseListSort,
} from 'shared/ui/list-controls';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { EntriesTable } from './EntriesTable';
import { entryKey, type ListEntry, STATUS_OPTIONS } from './listEntry';
import { NewSessionDrawer } from './NewSessionDrawer';
import { RunWorkflowDrawer } from './RunWorkflowDrawer';
import classes from './SessionsRunsPage.module.css';
import { useLiveEntries } from './useLiveEntries';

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

  useLiveEntries({ projectId: project.id, cableStream, entryMap, setEntryMap });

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
          <div data-tour="sessions-list">
            <EntriesTable entries={orderedEntries} projectId={project.id} sort={sort} onSort={onSort} />
          </div>
        </InfiniteScroll>
      )}

      <NewSessionDrawer projectId={project.id} opened={newSessionOpen} onClose={() => setNewSessionOpen(false)} />
      <RunWorkflowDrawer projectId={project.id} opened={runWorkflowOpen} onClose={() => setRunWorkflowOpen(false)} />
    </>
  );
};

setPageLayout(SessionsRunsPage, persistentProjectLayout);

export default SessionsRunsPage;
