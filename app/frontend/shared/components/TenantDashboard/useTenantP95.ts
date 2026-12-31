import { useMemo } from 'react';

import type { DayRange } from './aggregate';
import type { TenantWait } from './types';
import { useKeptJson } from './useKeptJson';

export type P95State = { status: 'loading' } | { status: 'failed' } | { status: 'ready'; p95: Map<number, number> };

const NOTHING: P95State = { status: 'ready', p95: new Map() };

/** Every company's p95 wait over the days, the last of them cut to its first `lastDayHours` when given. */
export function useTenantP95(base: string, range: DayRange | null, lastDayHours?: number): P95State {
  const query = range && new URLSearchParams({ from: range.start, to: range.end });
  if (lastDayHours) query?.set('hours', String(lastDayHours));
  const fetched = useKeptJson<TenantWait[]>(query && `${base}/waits.json?${query}`);

  return useMemo(() => {
    if (!fetched) return NOTHING;
    if (fetched.status !== 'ready') return fetched;
    return { status: 'ready', p95: new Map(fetched.data.map((row) => [row.companyId, row.p95])) };
  }, [fetched]);
}
