import type { DayRange, Grain } from './aggregate';
import { NO_BILLING_METHOD, type BillingMethodChoice, type Filters } from './filters';
import { ACCOUNT_STATUS_LABELS, ACCOUNT_TYPE_LABELS, BILLING_METHOD_LABELS } from './format';
import type { AccountStatus, AccountType, BillingMethod } from './types';

/** What the dashboard shows, as far as a reload or a shared link brings it back. */
export interface DashboardView {
  grain: Grain;
  /** The period picked from the list; null follows the current one. */
  period: string | null;
  custom: DayRange;
  filters: Filters;
}

const GRAINS: Grain[] = ['day', 'week', 'month', 'custom'];
const DEFAULT_GRAIN: Grain = 'week';
const STATUSES = Object.keys(ACCOUNT_STATUS_LABELS) as AccountStatus[];
const TYPES = Object.keys(ACCOUNT_TYPE_LABELS) as AccountType[];
const METHODS: BillingMethodChoice[] = [...(Object.keys(BILLING_METHOD_LABELS) as BillingMethod[]), NO_BILLING_METHOD];

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const PERIOD = /^\d{4}-\d{2}(-\d{2})?$/;

export const defaultCustomRange = (today: string): DayRange => ({ start: `${today.slice(0, 7)}-01`, end: today });

const dayOr = (value: string | null, fallback: string) => (value && DAY.test(value) ? value : fallback);

const among = <T extends string>(values: string[], allowed: T[]): T[] =>
  [...new Set(values)].filter((value): value is T => (allowed as string[]).includes(value));

/** The view a URL's query names; anything missing or malformed reads as the page's default. */
export function viewFromSearch(search: string, today: string): DashboardView {
  const params = new URLSearchParams(search);
  const grain = GRAINS.find((option) => option === params.get('grain')) ?? DEFAULT_GRAIN;
  const period = params.get('period');
  const custom = defaultCustomRange(today);

  return {
    grain,
    period: grain !== 'custom' && period && PERIOD.test(period) ? period : null,
    custom: { start: dayOr(params.get('start'), custom.start), end: dayOr(params.get('end'), custom.end) },
    filters: {
      query: params.get('q') ?? '',
      statuses: among(params.getAll('status'), STATUSES),
      types: among(params.getAll('type'), TYPES),
      methods: among(params.getAll('billing'), METHODS),
      createdFrom: dayOr(params.get('created_from'), ''),
      createdTo: dayOr(params.get('created_to'), ''),
    },
  };
}

/** The query naming `view`: `?…`, or empty when it is the page's default. */
export function searchOfView({ grain, period, custom, filters }: DashboardView): string {
  const params = new URLSearchParams();
  if (grain !== DEFAULT_GRAIN) params.set('grain', grain);
  if (grain === 'custom') {
    params.set('start', custom.start);
    params.set('end', custom.end);
  } else if (period) {
    params.set('period', period);
  }
  if (filters.query) params.set('q', filters.query);
  for (const status of filters.statuses) params.append('status', status);
  for (const type of filters.types) params.append('type', type);
  for (const method of filters.methods) params.append('billing', method);
  if (filters.createdFrom) params.set('created_from', filters.createdFrom);
  if (filters.createdTo) params.set('created_to', filters.createdTo);

  const query = params.toString();
  return query ? `?${query}` : '';
}
