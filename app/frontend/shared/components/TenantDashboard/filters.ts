import type { TenantSummary } from './aggregate';
import type { AccountSegment, AccountStatus, AccountType, BillingMethod } from './types';

export const NO_BILLING_METHOD = 'none';

export type BillingMethodChoice = BillingMethod | typeof NO_BILLING_METHOD;

/** The channel of a company no agency brought; any other channel is an agency's name. */
export const DIRECT_CHANNEL = 'direct';

export interface Filters {
  query: string;
  /** Who the account is to us; our copy only. */
  segments: AccountSegment[];
  statuses: AccountStatus[];
  types: AccountType[];
  methods: BillingMethodChoice[];
  channels: string[];
  /** UTC days as YYYY-MM-DD; an empty one leaves that end open. */
  createdFrom: string;
  createdTo: string;
}

export const NO_FILTERS: Filters = {
  query: '',
  segments: [],
  statuses: [],
  types: [],
  methods: [],
  channels: [],
  createdFrom: '',
  createdTo: '',
};

/**
 * What our copy of the page shows until someone clears it: customers only, so the
 * counts are of customers and not of our own accounts and partners.
 */
export const DEFAULT_SEGMENTS: AccountSegment[] = ['customer'];

/** Whether an account filter other than the segment is set. */
const hasOtherThanSegments = (filters: Filters) =>
  filters.statuses.length > 0 ||
  filters.types.length > 0 ||
  filters.methods.length > 0 ||
  filters.channels.length > 0 ||
  Boolean(filters.createdFrom || filters.createdTo);

/** Whether any account filter is set; the name search is not one of them. */
export const hasAccountFilters = (filters: Filters) => filters.segments.length > 0 || hasOtherThanSegments(filters);

export const isFiltered = (filters: Filters) => hasAccountFilters(filters) || filters.query.trim() !== '';

/**
 * Whether the segment is the only thing that narrows the page. Every company has
 * one segment, so the platform's own counts per segment still add up then.
 */
export const filtersBySegmentOnly = (filters: Filters) =>
  filters.segments.length > 0 && !hasOtherThanSegments(filters) && filters.query.trim() === '';

const among = <T>(chosen: T[], value: T | null) => !chosen.length || (value !== null && chosen.includes(value));

/** Whether a company passes every filter set: any of the values chosen for a field, and every field. */
export function matches(row: TenantSummary, filters: Filters): boolean {
  const needle = filters.query.trim().toLowerCase();
  if (needle && !row.name.toLowerCase().includes(needle)) return false;
  if (!among(filters.segments, row.accountSegment)) return false;
  if (!among(filters.statuses, row.accountStatus)) return false;
  if (!among(filters.types, row.accountType)) return false;
  if (!among<BillingMethodChoice>(filters.methods, row.billingMethod ?? NO_BILLING_METHOD)) return false;
  if (!among(filters.channels, row.channel ?? DIRECT_CHANNEL)) return false;

  let { createdFrom: from, createdTo: to } = filters;
  if (from && to && from > to) [from, to] = [to, from];
  if (!from && !to) return true;
  const day = row.createdAt?.slice(0, 10);
  if (!day) return false;
  return (!from || day >= from) && (!to || day <= to);
}

/** The channels a filter offers: Direct, then each agency a company in the report came through. */
export const channelChoices = (tenants: { channel?: string | null }[]) => [
  DIRECT_CHANNEL,
  ...Array.from(new Set(tenants.flatMap((tenant) => (tenant.channel ? [tenant.channel] : [])))).sort((a, b) =>
    a.localeCompare(b),
  ),
];

export const filterRows = (rows: TenantSummary[], filters: Filters) => rows.filter((row) => matches(row, filters));
