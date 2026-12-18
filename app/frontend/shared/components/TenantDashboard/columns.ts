import type { DashboardVariant } from './types';
import type { SortKey } from './urlState';

export type ColumnGroup = 'Queue' | 'Account' | 'Hours' | 'Money' | 'Workers' | 'Sessions';

export const COLUMN_GROUPS: ColumnGroup[] = ['Queue', 'Account', 'Hours', 'Money', 'Workers', 'Sessions'];

const storageKey = (variant: DashboardVariant) => `aixle.tenantDashboard.hiddenColumns.${variant}`;

/** The columns this browser hid, of those the page still has. */
export function readHiddenColumns(variant: DashboardVariant, known: SortKey[]): SortKey[] {
  try {
    const stored: unknown = JSON.parse(window.localStorage.getItem(storageKey(variant)) ?? '[]');
    return Array.isArray(stored) ? known.filter((key) => stored.includes(key)) : [];
  } catch {
    return [];
  }
}

export function writeHiddenColumns(variant: DashboardVariant, hidden: SortKey[]) {
  try {
    if (hidden.length > 0) window.localStorage.setItem(storageKey(variant), JSON.stringify(hidden));
    else window.localStorage.removeItem(storageKey(variant));
  } catch {
    // Storage refused (a private window, a full quota): the choice lasts until the page is left.
  }
}
