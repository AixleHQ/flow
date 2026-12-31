import type { CompareWith, DayRange, DeltaField, Grain } from './aggregate';
import { NO_BILLING_METHOD, type BillingMethodChoice, type Filters } from './filters';
import { ACCOUNT_SEGMENT_LABELS, ACCOUNT_STATUS_LABELS, ACCOUNT_TYPE_LABELS, BILLING_METHOD_LABELS } from './format';
import type { AccountSegment, AccountStatus, AccountType, BillingMethod } from './types';

const SORT_KEYS = [
  'name',
  'createdAt',
  'accountStatus',
  'accountType',
  'billingMethod',
  'channel',
  'utilization',
  'avgWaitSeconds',
  'p95WaitSeconds',
  'workerHours',
  'billableHours',
  'trialHours',
  'managedHours',
  'notBilledHours',
  'expectedRevenue',
  'managedCost',
  'busyHours',
  'minWorkers',
  'maxWorkers',
  'peakWorkers',
  'sessionsSucceeded',
  'sessionsFailed',
  'agencyCostCents',
] as const satisfies readonly (
  'name' | 'createdAt' | 'accountStatus' | 'accountType' | 'billingMethod' | 'channel' | DeltaField
)[];

export type SortKey = (typeof SORT_KEYS)[number];
export type Direction = 'ascending' | 'descending';

export interface Sort {
  key: SortKey;
  direction: Direction;
}

export const DEFAULT_SORT: Sort = { key: 'name', direction: 'ascending' };

/** What the dashboard shows, as far as a reload or a shared link brings it back. */
export interface DashboardView {
  grain: Grain;
  /** The period picked from the list; null follows the current one. */
  period: string | null;
  custom: DayRange;
  compareWith: CompareWith;
  filters: Filters;
  sort: Sort;
}

const GRAINS: Grain[] = ['day', 'week', 'month', 'custom'];
const DEFAULT_GRAIN: Grain = 'week';
const SEGMENTS = Object.keys(ACCOUNT_SEGMENT_LABELS) as AccountSegment[];
/** `segment=all`: the default segments cleared, which an absent parameter cannot say. */
const ALL_SEGMENTS = 'all';
const STATUSES = Object.keys(ACCOUNT_STATUS_LABELS) as AccountStatus[];
const TYPES = Object.keys(ACCOUNT_TYPE_LABELS) as AccountType[];
const METHODS: BillingMethodChoice[] = [...(Object.keys(BILLING_METHOD_LABELS) as BillingMethod[]), NO_BILLING_METHOD];

const LAST_WEEK = 'last_week';

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const PERIOD = /^\d{4}-\d{2}(-\d{2})?$/;

export const defaultCustomRange = (today: string): DayRange => ({ start: `${today.slice(0, 7)}-01`, end: today });

const dayOr = (value: string | null, fallback: string) => (value && DAY.test(value) ? value : fallback);

const among = <T extends string>(values: string[], allowed: readonly T[]): T[] =>
  [...new Set(values)].filter((value): value is T => (allowed as readonly string[]).includes(value));

function segmentsFrom(values: string[], defaults: AccountSegment[]): AccountSegment[] {
  if (!values.length) return defaults;
  if (values.includes(ALL_SEGMENTS)) return [];
  const chosen = among(values, SEGMENTS);
  return chosen.length ? chosen : defaults;
}

const sameSegments = (a: AccountSegment[], b: AccountSegment[]) =>
  a.length === b.length && a.every((segment) => b.includes(segment));

const DIRECTIONS = new Map<string, Direction>([
  ['asc', 'ascending'],
  ['desc', 'descending'],
]);

/** `sort=<column>.<asc|desc>`, as `createdAt.desc`. */
function sortFrom(value: string | null): Sort {
  const [key, suffix] = value?.split('.') ?? [];
  const known = SORT_KEYS.find((option) => option === key);
  const direction = suffix === undefined ? undefined : DIRECTIONS.get(suffix);
  return known && direction ? { key: known, direction } : DEFAULT_SORT;
}

/** `compare=last_week`, for a single day, or the day the comparison starts on. */
function compareFrom(value: string | null, grain: Grain): CompareWith {
  if (value === LAST_WEEK && grain === 'day') return 'lastWeek';
  return value && DAY.test(value) && !Number.isNaN(Date.parse(value)) ? { start: value } : 'previous';
}

/**
 * The view a URL's query names; anything missing or malformed reads as the page's default.
 * `defaultSegments`: what an absent segment filter means on this copy of the page.
 */
export function viewFromSearch(search: string, today: string, defaultSegments: AccountSegment[] = []): DashboardView {
  const params = new URLSearchParams(search);
  const grain = GRAINS.find((option) => option === params.get('grain')) ?? DEFAULT_GRAIN;
  const period = params.get('period');
  const custom = defaultCustomRange(today);

  return {
    grain,
    period: grain !== 'custom' && period && PERIOD.test(period) ? period : null,
    custom: { start: dayOr(params.get('start'), custom.start), end: dayOr(params.get('end'), custom.end) },
    compareWith: compareFrom(params.get('compare'), grain),
    filters: {
      query: params.get('q') ?? '',
      segments: segmentsFrom(params.getAll('segment'), defaultSegments),
      statuses: among(params.getAll('status'), STATUSES),
      types: among(params.getAll('type'), TYPES),
      methods: among(params.getAll('billing'), METHODS),
      // Agencies come and go, so any name reads back; the page drops one its report does not carry.
      channels: [...new Set(params.getAll('channel'))].filter(Boolean),
      createdFrom: dayOr(params.get('created_from'), ''),
      createdTo: dayOr(params.get('created_to'), ''),
    },
    sort: sortFrom(params.get('sort')),
  };
}

/** The query naming `view`: `?…`, or empty when it is the page's default. */
export function searchOfView(
  { grain, period, custom, compareWith, filters, sort }: DashboardView,
  defaultSegments: AccountSegment[] = [],
): string {
  const params = new URLSearchParams();
  if (grain !== DEFAULT_GRAIN) params.set('grain', grain);
  if (grain === 'custom') {
    params.set('start', custom.start);
    params.set('end', custom.end);
  } else if (period) {
    params.set('period', period);
  }
  if (typeof compareWith === 'object') params.set('compare', compareWith.start);
  else if (compareWith === 'lastWeek' && grain === 'day') params.set('compare', LAST_WEEK);
  if (filters.query) params.set('q', filters.query);
  if (!sameSegments(filters.segments, defaultSegments)) {
    if (!filters.segments.length) params.set('segment', ALL_SEGMENTS);
    for (const segment of filters.segments) params.append('segment', segment);
  }
  for (const status of filters.statuses) params.append('status', status);
  for (const type of filters.types) params.append('type', type);
  for (const method of filters.methods) params.append('billing', method);
  for (const channel of filters.channels) params.append('channel', channel);
  if (filters.createdFrom) params.set('created_from', filters.createdFrom);
  if (filters.createdTo) params.set('created_to', filters.createdTo);
  if (sort.key !== DEFAULT_SORT.key || sort.direction !== DEFAULT_SORT.direction) {
    params.set('sort', `${sort.key}.${sort.direction === 'ascending' ? 'asc' : 'desc'}`);
  }

  const query = params.toString();
  return query ? `?${query}` : '';
}
