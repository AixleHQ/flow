import { Link } from '@inertiajs/react';
import { Anchor, Button, Center, Loader, Select } from '@mantine/core';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import { apiRequest } from 'shared/lib/apiFetch';
import { apiV1ProjectWorkflowRunsPath, companyProjectSessionsPath } from 'shared/routes';
import { DEFAULT_LIST_SORT, formatListSort, type ListSort } from 'shared/ui/list-controls';

import { EntriesTable } from '../Sessions/EntriesTable';
import { entryKey, type ListEntry, STATUS_OPTIONS } from '../Sessions/listEntry';
import { useLiveEntries } from '../Sessions/useLiveEntries';

import classes from './RunsTab.module.css';

// Only a session can be suspended.
const RUN_STATUS_OPTIONS = STATUS_OPTIONS.filter((option) => option.value !== 'suspended');

interface RunsPage {
  entries: ListEntry[];
  total: number;
  next_page: number | null;
}

interface RunsTabProps {
  projectId: number;
  workflowId: number;
  isDraft: boolean;
  cableStream?: string;
}

export function RunsTab({ projectId, workflowId, isDraft, cableStream }: RunsTabProps) {
  const [status, setStatus] = useState<string | null>(null);
  const [sort, setSort] = useState<ListSort>(DEFAULT_LIST_SORT);
  const [entryMap, setEntryMap] = useState<Map<string, ListEntry>>(new Map());
  const [total, setTotal] = useState<number | null>(null);
  const [nextPage, setNextPage] = useState<number | null>(null);
  const [askedPage, setAskedPage] = useState(1);
  const [phase, setPhase] = useState<'loading' | 'ready' | 'failed'>('loading');
  const latestRequest = useRef(0);

  const load = useCallback(
    async (page: number) => {
      const request = ++latestRequest.current;
      setAskedPage(page);
      setPhase('loading');
      try {
        const result = await apiRequest<RunsPage>(
          apiV1ProjectWorkflowRunsPath(projectId, workflowId, {
            page,
            q: { s: formatListSort(sort) },
            ...(status ? { status } : {}),
          }),
        );
        if (request !== latestRequest.current) return;
        const rows = result.entries.map((e) => [entryKey(e), e] as const);
        // A run started meanwhile shifts the pages, so one may bring a row already shown.
        setEntryMap((prev) => new Map(page === 1 ? rows : [...prev, ...rows]));
        setTotal(result.total);
        setNextPage(result.next_page);
        setPhase('ready');
      } catch {
        if (request !== latestRequest.current) return;
        // The rows still shown answer the filter and the order chosen before these.
        if (page === 1) {
          setEntryMap(new Map());
          setTotal(null);
        }
        setPhase('failed');
      }
    },
    [projectId, workflowId, sort, status],
  );

  useEffect(() => {
    void load(1);
    return () => {
      latestRequest.current += 1;
    };
  }, [load]);

  useLiveEntries({ projectId, cableStream, entryMap, setEntryMap });

  const entries = useMemo(() => [...entryMap.values()], [entryMap]);
  const reloading = phase === 'loading' && askedPage === 1 && entries.length > 0;

  return (
    <div className={classes.tab}>
      <div className={classes.bar}>
        <Select
          placeholder="Status"
          aria-label="Filter by status"
          data={RUN_STATUS_OPTIONS}
          value={status}
          onChange={setStatus}
          clearable
          w={140}
        />
        {total !== null && (
          <span className={classes.count}>
            {total} {total === 1 ? 'run' : 'runs'}
          </span>
        )}
        {!isDraft && (
          <Anchor
            component={Link}
            href={companyProjectSessionsPath(projectId, { type: 'run', workflow_id: workflowId })}
            fz={12}
            className={classes.fullList}
          >
            Open in Sessions &amp; Runs
          </Anchor>
        )}
      </div>

      {entries.length > 0 && (
        <div className={reloading ? classes.reloading : undefined} aria-busy={reloading}>
          <EntriesTable entries={entries} projectId={projectId} sort={sort} onSort={setSort} />
        </div>
      )}

      {phase === 'loading' && !reloading && (
        <Center py="md">
          <Loader size="sm" aria-label="Loading runs" />
        </Center>
      )}
      {phase === 'failed' && (
        <div className={classes.message} role="alert">
          <p>The runs could not be loaded.</p>
          <Button variant="light" size="xs" onClick={() => load(askedPage)}>
            Try again
          </Button>
        </div>
      )}
      {phase === 'ready' && entries.length === 0 && (
        <div className={classes.message}>
          {status ? 'No runs with this status.' : `This ${isDraft ? 'draft' : 'workflow'} has not run yet.`}
        </div>
      )}
      {phase === 'ready' && nextPage !== null && (
        <Center py="md">
          <Button variant="light" size="xs" onClick={() => load(nextPage)}>
            Load more
          </Button>
        </Center>
      )}
    </div>
  );
}
