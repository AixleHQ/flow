import { useCallback, useEffect, useRef, useState } from 'react';

import type BoardTask from 'types/generated/BoardTask';

import { apiFetch, notifyApiFailure, toApiError } from 'shared/lib/apiFetch';
import { apiV1ProjectTasksPath } from 'shared/routes';

import { normalizeTask } from '../Board/normalizeTask';
import type { Task } from '../Board/types';

/** A page of tasks that did not load. `requestId` is the server's id for the request, when it answered. */
export class TaskRowsError extends Error {
  constructor(
    message: string,
    readonly requestId: string | null,
  ) {
    super(message);
    this.name = 'TaskRowsError';
  }
}

interface TaskPage {
  rows: Task[];
  total: number;
}

async function fetchTaskPage(projectId: number, query: string, offset: number, limit: number): Promise<TaskPage> {
  const params = new URLSearchParams(query);
  params.set('sort', 'updated');
  params.set('view', 'card');
  params.set('limit', String(limit));
  params.set('offset', String(offset));
  let res: Response;
  try {
    res = await apiFetch(`${apiV1ProjectTasksPath(projectId)}?${params.toString()}`);
  } catch (error) {
    throw new TaskRowsError(error instanceof Error ? error.message : 'Network error', null);
  }
  if (!res.ok) throw new TaskRowsError((await toApiError(res)).message, res.headers.get('X-Request-Id'));

  const rows = ((await res.json()) as BoardTask[]).map(normalizeTask);
  const total = Number(res.headers.get('X-Total-Count'));
  return { rows, total: res.headers.has('X-Total-Count') && Number.isFinite(total) ? total : offset + rows.length };
}

function appendNew(rows: Task[], page: Task[]): Task[] {
  const ids = new Set(rows.map((row) => row.id));
  return [...rows, ...page.filter((row) => !ids.has(row.id))];
}

// The most tasks one request returns (PaginationConcern::MAX_PER_PAGE).
const MAX_PAGE_SIZE = 100;

/** The first `limit` rows, read in requests the server answers in full. */
async function fetchTopRows(projectId: number, query: string, limit: number): Promise<TaskPage> {
  let rows: Task[] = [];
  let total = 0;
  let read = 0;
  while (read < limit) {
    const want = Math.min(MAX_PAGE_SIZE, limit - read);
    const page = await fetchTaskPage(projectId, query, read, want);
    rows = appendNew(rows, page.rows);
    read += page.rows.length;
    total = page.total;
    if (page.rows.length < want) break;
  }
  return { rows, total };
}

type Status = 'loading' | 'ready' | 'error';

/**
 * The Tasks list's rows, newest change first, a page at a time. A new query starts over;
 * a refresh reloads every row already shown, so a live update keeps the list as long as it was.
 */
export function useTaskRows(projectId: number, query: string, pageSize: number) {
  const [status, setStatus] = useState<Status>('loading');
  const [rows, setRows] = useState<Task[]>([]);
  const [total, setTotal] = useState(0);
  const [error, setError] = useState<TaskRowsError | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  // Each load or refresh supersedes every request before it: a late answer to an older query is dropped.
  const generation = useRef(0);
  const shown = useRef(0);
  shown.current = rows.length;

  const load = useCallback(() => {
    const current = ++generation.current;
    setStatus('loading');
    setLoadingMore(false);
    fetchTaskPage(projectId, query, 0, pageSize).then(
      (page) => {
        if (current !== generation.current) return;
        setRows(page.rows);
        setTotal(page.total);
        setError(null);
        setStatus('ready');
      },
      (failure: TaskRowsError) => {
        if (current !== generation.current) return;
        setError(failure);
        setStatus('error');
      },
    );
  }, [projectId, query, pageSize]);

  useEffect(() => load(), [load]);

  const refresh = useCallback(() => {
    if (status !== 'ready') return;
    const current = ++generation.current;
    setLoadingMore(false);
    fetchTopRows(projectId, query, Math.max(pageSize, shown.current)).then(
      (page) => {
        if (current !== generation.current) return;
        setRows(page.rows);
        setTotal(page.total);
      },
      () => {},
    );
  }, [status, projectId, query, pageSize]);

  const loadMore = useCallback(() => {
    const current = generation.current;
    setLoadingMore(true);
    fetchTaskPage(projectId, query, shown.current, pageSize).then(
      (page) => {
        if (current !== generation.current) return;
        setRows((prev) => appendNew(prev, page.rows));
        setTotal(page.total);
        setLoadingMore(false);
      },
      (failure: TaskRowsError) => {
        if (current !== generation.current) return;
        setLoadingMore(false);
        notifyApiFailure(failure, "Couldn't load more tasks.");
      },
    );
  }, [projectId, query, pageSize]);

  /** Puts a task's newer copy, from the drawer, in its row. */
  const replaceRow = useCallback((task: Task) => {
    setRows((prev) =>
      prev.some((row) => row.id === task.id) ? prev.map((row) => (row.id === task.id ? task : row)) : prev,
    );
  }, []);

  return {
    status,
    rows,
    total,
    error,
    hasMore: rows.length < total,
    loadingMore,
    loadMore,
    retry: load,
    refresh,
    replaceRow,
  };
}
