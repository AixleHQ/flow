import type { DayCut } from './aggregate';
import type { AgencyCost, UsageDay } from './types';
import { useKeptJson, type Fetched } from './useKeptJson';

export interface FirstHours {
  days: UsageDay[];
  /** An agency's copy only. */
  agencyCosts?: AgencyCost[];
}

/** Every company's row for the first hours of one day, which the page's whole days cannot give. */
export function useFirstHours(base: string, cut: DayCut | null): Fetched<FirstHours> | null {
  return useKeptJson<FirstHours>(
    cut && `${base}/first_hours.json?${new URLSearchParams({ day: cut.day, hours: String(cut.hours) })}`,
  );
}
