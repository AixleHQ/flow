import type {
  AccountSegment,
  AccountStatus,
  AccountType,
  AgencyCost,
  BillingClass,
  BillingMethod,
  Tenant,
  UsageDay,
} from './types';

// Days are UTC calendar days written as YYYY-MM-DD; weeks start on Monday.

export type Grain = 'day' | 'week' | 'month' | 'custom';

export interface DayRange {
  start: string;
  end: string;
}

/**
 * What the selected period is compared with: the one before it, the same day a
 * week earlier (a single day only), or as many days from a day somebody chose.
 */
export type CompareWith = 'previous' | 'lastWeek' | { start: string };

/** A day counted only up to an hour, from its start. */
export interface DayCut {
  day: string;
  hours: number;
}

export interface TenantSummary {
  tenantId: number;
  name: string;
  firstDay: string;
  lastDay: string;
  workerHours: number;
  /** What the meter billed, from its ledger: Stripe's and AWS Marketplace's together. */
  billableHours: number;
  stripeHours: number;
  awsHours: number;
  trialHours: number;
  managedHours: number;
  /** Worker hours nobody pays for and we did not mean to give away. */
  notBilledHours: number;
  /** Billable hours at the list price, in US dollars, before the AWS Marketplace fee. */
  expectedRevenue: number;
  /** Managed hours at the list price: the capacity we give away. */
  managedCost: number;
  busyHours: number;
  minWorkers: number;
  maxWorkers: number;
  peakWorkers: number;
  utilization: number | null;
  avgWaitSeconds: number | null;
  /** Fetched per period by withP95: a percentile cannot be summed from days. */
  p95WaitSeconds: number | null;
  sessionsSucceeded: number;
  sessionsFailed: number;
  billingClass: BillingClass;
  /** Null for a company the report sent no tenant for. */
  createdAt: string | null;
  accountStatus: AccountStatus | null;
  accountType: AccountType | null;
  accountSegment: AccountSegment | null;
  billingMethod: BillingMethod | null;
  /** The agency the company is attached to now; null when it came directly. */
  channel: string | null;
  /** The model cost of the sessions an agency's own people ran there; zero in our copy, which has none. */
  agencyCostCents: number;
}

export interface Totals {
  workerHours: number;
  billableHours: number;
  stripeHours: number;
  awsHours: number;
  trialHours: number;
  managedHours: number;
  notBilledHours: number;
  expectedRevenue: number;
  managedCost: number;
  busyHours: number;
  sessionsSucceeded: number;
  sessionsFailed: number;
  agencyCostCents: number;
}

const DAY_MS = 86_400_000;

const toTime = (day: string) => Date.parse(`${day}T00:00:00Z`);
const toDay = (time: number) => new Date(time).toISOString().slice(0, 10);

export const todayOf = (now: Date) => toDay(now.getTime());
export const addDays = (day: string, count: number) => toDay(toTime(day) + count * DAY_MS);
export const daysBetween = (from: string, to: string) => Math.round((toTime(to) - toTime(from)) / DAY_MS);
export const mondayOf = (day: string) => addDays(day, -((new Date(toTime(day)).getUTCDay() + 6) % 7));

const lastDayOfMonth = (month: string) => {
  const [year, index] = month.split('-').map(Number);
  return toDay(Date.UTC(year, index, 0));
};

const previousMonth = (month: string) => {
  const [year, index] = month.split('-').map(Number);
  return toDay(Date.UTC(year, index - 2, 1)).slice(0, 7);
};

const minDay = (a: string, b: string) => (a < b ? a : b);

const unlimitedShare = (row: UsageDay) => Math.min(1, row.unlimitedSeconds / (row.hours * 3600));

// The meter offers nothing while a company has no limit, so that time counts as
// worker hours exactly what its workers were busy: fully used. A day the limit
// was set or cleared on is split by the share of it without one.
const workerSecondsOf = (row: UsageDay) => row.offeredSeconds + row.occupiedSeconds * unlimitedShare(row);

// The billed seconds are the ledger's and come first. The trial and managed
// seconds are summed by the hour, while the worker seconds take a day's unlimited
// share, so each is capped at what is left, and the four parts add up to the
// worker seconds.
interface BillingSeconds {
  stripe: number;
  aws: number;
  trial: number;
  managed: number;
  notBilled: number;
}

function billingSecondsOf(row: UsageDay): BillingSeconds {
  const worker = workerSecondsOf(row);
  const stripe = row.billedStripeSeconds ?? 0;
  const aws = row.billedAwsSeconds ?? 0;
  const unbilled = Math.max(0, worker - stripe - aws);
  const trial = Math.min(row.trialSeconds ?? 0, unbilled);
  const managed = Math.min(row.managedSeconds ?? 0, unbilled - trial);
  return { stripe, aws, trial, managed, notBilled: unbilled - trial - managed };
}

export function periodOf(grain: Exclude<Grain, 'custom'>, day: string): string {
  if (grain === 'week') return mondayOf(day);
  if (grain === 'month') return day.slice(0, 7);
  return day;
}

export function rangeOf(grain: Exclude<Grain, 'custom'>, period: string): DayRange {
  if (grain === 'week') return { start: period, end: addDays(period, 6) };
  if (grain === 'month') return { start: `${period}-01`, end: lastDayOfMonth(period) };
  return { start: period, end: period };
}

/** Every period that has data, newest first. */
export function periodsFor(grain: Exclude<Grain, 'custom'>, days: UsageDay[]): string[] {
  return Array.from(new Set(days.map((row) => periodOf(grain, row.day))))
    .sort()
    .reverse();
}

/**
 * The stretch a period is compared with. A period still under way is compared
 * with the same number of days, so a half-finished month is not set against a
 * whole one.
 */
export function comparisonRange(
  grain: Grain,
  range: DayRange,
  dataEnd: string,
  compareWith: CompareWith = 'previous',
): DayRange | null {
  const effectiveEnd = minDay(range.end, dataEnd);
  if (effectiveEnd < range.start) return null;

  if (typeof compareWith === 'object') {
    return { start: compareWith.start, end: addDays(compareWith.start, daysBetween(range.start, effectiveEnd)) };
  }
  if (grain === 'day') {
    const day = addDays(range.start, compareWith === 'lastWeek' ? -7 : -1);
    return { start: day, end: day };
  }

  if (grain === 'month') {
    const start = `${previousMonth(range.start.slice(0, 7))}-01`;
    const fullEnd = addDays(range.start, -1);
    if (dataEnd >= range.end) return { start, end: fullEnd };
    return { start, end: minDay(addDays(start, daysBetween(range.start, effectiveEnd)), fullEnd) };
  }

  const length = daysBetween(range.start, effectiveEnd);
  const start = grain === 'week' ? addDays(range.start, -7) : addDays(range.start, -1 - length);
  return { start, end: addDays(start, length) };
}

/** The day that is measured only in part so far: null once its last hour is in. */
export function dayUnderWay(measuredThrough: string | null): DayCut | null {
  if (!measuredThrough) return null;
  const hours = new Date(measuredThrough).getUTCHours();
  return hours > 0 ? { day: measuredThrough.slice(0, 10), hours } : null;
}

/** The latest day a comparison can start on and still end by the last whole day. */
export const latestCompareStart = (range: DayRange, dataEnd: string, lastWholeDay: string) =>
  addDays(lastWholeDay, -daysBetween(range.start, minDay(range.end, dataEnd)));

/**
 * Where a period reaches into the day under way, the last day it is compared with
 * counts up to the same hour: eighteen hours are not set against twenty-four.
 */
export function comparisonCut(
  range: DayRange,
  dataEnd: string,
  comparison: DayRange,
  underWay: DayCut | null,
): DayCut | null {
  const effectiveEnd = minDay(range.end, dataEnd);
  if (!underWay || effectiveEnd !== underWay.day) return null;
  // A shorter month before is compared whole, so its last day does not stand for today.
  if (daysBetween(comparison.start, comparison.end) !== daysBetween(range.start, effectiveEnd)) return null;
  return { day: comparison.end, hours: underWay.hours };
}

/** The rows with those of one day replaced. */
export const withDay = <T extends { day: string }>(rows: T[], day: string, replacement: T[]): T[] => [
  ...rows.filter((row) => row.day !== day),
  ...replacement,
];

/** `workerHourRate`: the list price in US dollars that billable and managed hours are priced at. */
export function summarize(
  days: UsageDay[],
  tenants: Tenant[],
  range: DayRange,
  agencyCosts: AgencyCost[] = [],
  workerHourRate = 0,
): TenantSummary[] {
  const byId = new Map(tenants.map((tenant) => [tenant.id, tenant]));
  const byTenant = new Map<number, UsageDay[]>();
  for (const row of days) {
    if (row.day < range.start || row.day > range.end) continue;
    const rows = byTenant.get(row.companyId) ?? [];
    rows.push(row);
    byTenant.set(row.companyId, rows);
  }
  const costs = new Map<number, number>();
  for (const cost of agencyCosts) {
    if (cost.day < range.start || cost.day > range.end) continue;
    costs.set(cost.companyId, (costs.get(cost.companyId) ?? 0) + cost.costCents);
  }

  return Array.from(byTenant, ([tenantId, rows]) => {
    rows.sort((a, b) => a.day.localeCompare(b.day));
    const sum = (pick: (row: UsageDay) => number) => rows.reduce((total, row) => total + pick(row), 0);
    const worker = sum(workerSecondsOf);
    const billing = rows.map(billingSecondsOf);
    const hoursOf = (pick: (split: BillingSeconds) => number) =>
      billing.reduce((total, split) => total + pick(split), 0) / 3600;
    const stripeHours = hoursOf((split) => split.stripe);
    const awsHours = hoursOf((split) => split.aws);
    const managedHours = hoursOf((split) => split.managed);
    const busy = sum((row) => row.occupiedSeconds);
    const admitted = sum((row) => row.sessionsAdmitted);
    const bounded = rows.flatMap((row) => (row.limitMin === null ? [] : [row.limitMin]));
    const maxima = rows.flatMap((row) => (row.limitMax === null ? [] : [row.limitMax]));
    const everUnlimited = rows.some((row) => row.unlimitedSeconds > 0);
    const tenant = byId.get(tenantId);

    return {
      tenantId,
      name: tenant?.name ?? `Company #${tenantId}`,
      firstDay: rows[0].day,
      lastDay: rows[rows.length - 1].day,
      workerHours: worker / 3600,
      billableHours: stripeHours + awsHours,
      stripeHours,
      awsHours,
      trialHours: hoursOf((split) => split.trial),
      managedHours,
      notBilledHours: hoursOf((split) => split.notBilled),
      expectedRevenue: (stripeHours + awsHours) * workerHourRate,
      managedCost: managedHours * workerHourRate,
      busyHours: busy / 3600,
      minWorkers: bounded.length ? Math.min(...bounded) : Infinity,
      maxWorkers: everUnlimited || !maxima.length ? Infinity : Math.max(...maxima),
      peakWorkers: Math.max(...rows.map((row) => row.peakWorkers)),
      utilization: worker > 0 ? busy / worker : null,
      avgWaitSeconds: admitted > 0 ? sum((row) => row.waitSecondsTotal) / admitted : null,
      p95WaitSeconds: null,
      sessionsSucceeded: sum((row) => row.sessionsSucceeded),
      sessionsFailed: sum((row) => row.sessionsFailed),
      billingClass: rows[rows.length - 1].billingClass,
      createdAt: tenant?.createdAt ?? null,
      accountStatus: tenant?.accountStatus ?? null,
      accountType: tenant?.accountType ?? null,
      accountSegment: tenant?.accountSegment ?? null,
      billingMethod: tenant?.billingMethod ?? null,
      channel: tenant?.channel ?? null,
      agencyCostCents: costs.get(tenantId) ?? 0,
    };
  });
}

/** The rows with each tenant's p95 wait for the same days, as the server measured it. */
export function withP95(rows: TenantSummary[], p95: Map<number, number> | undefined): TenantSummary[] {
  if (!p95) return rows;
  return rows.map((row) => ({ ...row, p95WaitSeconds: p95.get(row.tenantId) ?? null }));
}

export interface Workers {
  paying: number;
  trial: number;
  managed: number;
  /** Workers of companies that run free without being managed, which should never happen. */
  unbilled: number;
}

const WORKER_GROUP: Partial<Record<BillingClass, keyof Workers>> = {
  paying: 'paying',
  trial: 'trial',
  managed: 'managed',
  no_customer: 'unbilled',
  unlimited: 'unbilled',
};

export const workerTotal = (workers: Workers) => workers.paying + workers.trial + workers.managed + workers.unbilled;

/**
 * The workers the given companies were offered on average over the range's
 * measured hours — what an invoice charges for — split by each day's billing
 * class. A company without a limit is offered nothing to average, so it counts
 * at the most workers it held at once.
 */
export function workersOf(days: UsageDay[], range: DayRange, companies: Set<number>): Workers | null {
  const hoursByDay = new Map<string, number>();
  const byCompany = new Map<number, UsageDay[]>();
  for (const row of days) {
    if (row.day < range.start || row.day > range.end) continue;
    hoursByDay.set(row.day, Math.max(hoursByDay.get(row.day) ?? 0, row.hours));
    if (!companies.has(row.companyId)) continue;
    const rows = byCompany.get(row.companyId) ?? [];
    rows.push(row);
    byCompany.set(row.companyId, rows);
  }
  const periodSeconds = Array.from(hoursByDay.values()).reduce((total, hours) => total + hours, 0) * 3600;
  if (!periodSeconds) return null;

  const workers: Workers = { paying: 0, trial: 0, managed: 0, unbilled: 0 };
  for (const rows of byCompany.values()) {
    const offered = rows.reduce((total, row) => total + row.offeredSeconds, 0);
    if (offered === 0 && rows.some((row) => row.unlimitedSeconds > 0)) {
      const latest = rows.reduce((last, row) => (row.day > last.day ? row : last));
      const group = WORKER_GROUP[latest.billingClass];
      if (group) workers[group] += Math.max(...rows.map((row) => row.peakWorkers));
      continue;
    }
    for (const row of rows) {
      const group = WORKER_GROUP[row.billingClass];
      if (group) workers[group] += row.offeredSeconds / periodSeconds;
    }
  }
  return workers;
}

export function totalsOf(rows: TenantSummary[]): Totals | null {
  if (!rows.length) return null;
  const sum = (pick: (row: TenantSummary) => number) => rows.reduce((total, row) => total + pick(row), 0);
  return {
    workerHours: sum((row) => row.workerHours),
    billableHours: sum((row) => row.billableHours),
    stripeHours: sum((row) => row.stripeHours),
    awsHours: sum((row) => row.awsHours),
    trialHours: sum((row) => row.trialHours),
    managedHours: sum((row) => row.managedHours),
    notBilledHours: sum((row) => row.notBilledHours),
    expectedRevenue: sum((row) => row.expectedRevenue),
    managedCost: sum((row) => row.managedCost),
    busyHours: sum((row) => row.busyHours),
    sessionsSucceeded: sum((row) => row.sessionsSucceeded),
    sessionsFailed: sum((row) => row.sessionsFailed),
    agencyCostCents: sum((row) => row.agencyCostCents),
  };
}

export interface ByChannel<T> {
  direct: T;
  agencies: T;
}

/** The companies that came to us directly, and those any agency brought. */
export const byChannel = <T extends { channel?: string | null }>(rows: T[]): ByChannel<T[]> => ({
  direct: rows.filter((row) => !row.channel),
  agencies: rows.filter((row) => Boolean(row.channel)),
});

export type DeltaField =
  | 'workerHours'
  | 'billableHours'
  | 'trialHours'
  | 'managedHours'
  | 'notBilledHours'
  | 'expectedRevenue'
  | 'managedCost'
  | 'busyHours'
  | 'minWorkers'
  | 'maxWorkers'
  | 'peakWorkers'
  | 'utilization'
  | 'avgWaitSeconds'
  | 'p95WaitSeconds'
  | 'sessionsSucceeded'
  | 'sessionsFailed'
  | 'agencyCostCents';

/** A figure that changes from one period to the next: a table column, or the tiles' average workers. */
export type ChangeField = DeltaField | 'averageWorkers';

export interface Delta {
  text: string;
  tone: 'good' | 'bad' | 'neutral';
}

// Which way is better. Hours, limits and cost have no better direction: more of
// any is neither good nor bad on its own. Billed hours and revenue are the
// exception, and hours nobody pays for are better fewer.
const BETTER: Partial<Record<ChangeField, 1 | -1>> = {
  billableHours: 1,
  expectedRevenue: 1,
  notBilledHours: -1,
  utilization: 1,
  avgWaitSeconds: -1,
  p95WaitSeconds: -1,
  sessionsSucceeded: 1,
  sessionsFailed: -1,
};

const WORKER_FIELDS: ChangeField[] = ['minWorkers', 'maxWorkers', 'peakWorkers', 'averageWorkers'];

const signed = (value: number, unit: string) =>
  value > 0 ? `▲ +${value}${unit}` : value < 0 ? `▼ −${Math.abs(value)}${unit}` : `0${unit}`;

/** The change from the period compared with: points for utilization, a count for workers, a percentage otherwise. */
export function deltaOf(field: ChangeField, current: number | null, previous: number | null): Delta | null {
  if (current === null || previous === null || !Number.isFinite(current) || !Number.isFinite(previous)) return null;

  let change: number;
  let text: string;
  if (field === 'utilization') {
    change = Math.round((current - previous) * 100);
    text = signed(change, ' pts');
  } else if (WORKER_FIELDS.includes(field)) {
    change = Math.round((current - previous) * 10) / 10;
    text = change === 0 ? 'no change' : signed(change, '');
  } else if (previous === 0) {
    return { text: current === 0 ? '0%' : 'new', tone: 'neutral' };
  } else {
    change = Math.round(((current - previous) / previous) * 100);
    text = signed(change, '%');
  }

  const better = BETTER[field];
  const tone = better && change !== 0 ? (change * better > 0 ? 'good' : 'bad') : 'neutral';
  return { text, tone };
}
