import { type Dispatch, type SetStateAction, useCallback, useRef } from 'react';

import { apiFetch } from 'shared/lib/apiFetch';
import { type RowChanges, useCableRowUpdates } from 'shared/lib/hooks/useCableRowUpdates';
import { rowsCompanyProjectSessionsPath } from 'shared/routes';

import { entryKey, type ListEntry } from './listEntry';

interface Options {
  projectId: number;
  cableStream: string | undefined;
  /** The rows shown, by entryKey. */
  entryMap: Map<string, ListEntry>;
  setEntryMap: Dispatch<SetStateAction<Map<string, ListEntry>>>;
}

/** Fetches a shown session or run back when the server says it changed. */
export function useLiveEntries({ projectId, cableStream, entryMap, setEntryMap }: Options) {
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
        rowsCompanyProjectSessionsPath(projectId, { session_ids: sessionsToFetch, run_ids: [...runsToFetch] }),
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
    [projectId, setEntryMap],
  );

  const shownIds = useCallback((): RowChanges => {
    const entries = [...entryMapRef.current.values()];
    return {
      sessionIds: entries.filter((e) => e.kind === 'session').map((e) => e.id),
      runIds: entries.filter((e) => e.kind === 'run').map((e) => e.id),
    };
  }, []);

  useCableRowUpdates(cableStream, onRowChanges, { resyncIds: shownIds });
}
