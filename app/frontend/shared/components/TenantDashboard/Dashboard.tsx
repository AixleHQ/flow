import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react';

import { formatCostCents } from 'shared/lib/formatUsage';

import {
  addDays,
  byChannel,
  comparisonCut,
  comparisonRange,
  dayUnderWay,
  deltaOf,
  latestCompareStart,
  periodOf,
  periodsFor,
  rangeOf,
  summarize,
  todayOf,
  totalsOf,
  withDay,
  withP95,
  workersOf,
  type CompareWith,
  type DayRange,
  type DeltaField,
  type Grain,
  type TenantSummary,
  type Totals,
} from './aggregate';
import ColumnPicker from './ColumnPicker';
import { readHiddenColumns, writeHiddenColumns, type ColumnGroup } from './columns';
import CompanyDetail from './CompanyDetail';
import classes from './Dashboard.module.css';
import FilterBar from './FilterBar';
import {
  channelChoices,
  DEFAULT_SEGMENTS,
  filterRows,
  filtersBySegmentOnly,
  isFiltered,
  type Filters,
} from './filters';
import {
  ACCOUNT_STATUS_LABELS,
  ACCOUNT_TYPE_LABELS,
  BILLING_METHOD_LABELS,
  channelLabel,
  formatCount,
  formatHours,
  formatMoney,
  formatPercent,
  formatWait,
  showsHours,
  formatWorkers,
} from './format';
import Tiles, { BillingTiles } from './Tiles';
import type { AccountSegment, BillingClass, DashboardData, DashboardPaths, DashboardVariant, Snapshot } from './types';
import { DEFAULT_SORT, searchOfView, viewFromSearch, type Sort, type SortKey } from './urlState';
import { useFirstHours } from './useFirstHours';
import { useTenantP95 } from './useTenantP95';

// Safari refuses history.replaceState past 100 calls in 30 seconds, which typing a search could reach.
const URL_WRITE_DELAY_MS = 300;

const UNBILLED: BillingClass[] = ['unlimited', 'no_customer'];

const GRAINS: { grain: Grain; label: string }[] = [
  { grain: 'day', label: 'Day' },
  { grain: 'week', label: 'Week' },
  { grain: 'month', label: 'Month' },
  { grain: 'custom', label: 'Custom' },
];

const PREVIOUS_LABELS: Record<Grain, string> = {
  day: 'Previous day',
  week: 'Previous week',
  month: 'Previous month',
  custom: 'Previous period',
};

const dateOf = (day: string) => new Date(`${day}T00:00:00Z`);
const monthLabel = new Intl.DateTimeFormat('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
const shortDay = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' });
const longDay = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' });
const weekday = new Intl.DateTimeFormat('en-US', {
  weekday: 'short',
  month: 'short',
  day: 'numeric',
  year: 'numeric',
  timeZone: 'UTC',
});
const instant = new Intl.DateTimeFormat('en-US', {
  month: 'short',
  day: 'numeric',
  year: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
  timeZone: 'UTC',
});

const spanOf = (range: DayRange) =>
  range.start === range.end
    ? weekday.format(dateOf(range.start))
    : `${shortDay.format(dateOf(range.start))} – ${longDay.format(dateOf(range.end))}`;

function periodLabel(grain: Grain, period: string, current: string) {
  const suffix = period === current ? ' (current)' : '';
  if (grain === 'month') return `${monthLabel.format(dateOf(`${period}-01`))}${suffix}`;
  if (grain === 'week') return `Week of ${longDay.format(dateOf(period))}${suffix}`;
  return weekday.format(dateOf(period));
}

const accountStatusOf = (row: TenantSummary) => (row.accountStatus ? ACCOUNT_STATUS_LABELS[row.accountStatus] : null);
const accountTypeOf = (row: TenantSummary) => (row.accountType ? ACCOUNT_TYPE_LABELS[row.accountType] : '—');
const billingMethodOf = (row: TenantSummary) => (row.billingMethod ? BILLING_METHOD_LABELS[row.billingMethod] : '—');

function sortValue(row: TenantSummary, key: SortKey): number | string {
  if (key === 'name') return row.name.toLowerCase();
  if (key === 'createdAt') return row.createdAt ? Date.parse(row.createdAt) : -Infinity;
  if (key === 'accountStatus') return accountStatusOf(row)?.label ?? '—';
  if (key === 'accountType') return accountTypeOf(row);
  if (key === 'billingMethod') return billingMethodOf(row);
  if (key === 'channel') return channelLabel(row.channel);
  // Missing values sort below every real one.
  return row[key] ?? -Infinity;
}

interface CellContext {
  previous: TenantSummary | undefined;
  p95Loading: boolean;
}

interface Column {
  key: SortKey;
  label: string;
  cell: (row: TenantSummary, context: CellContext) => ReactNode;
  numeric?: boolean;
  total?: Extract<keyof Totals, DeltaField>;
}

const deltaCell = (field: DeltaField, value: number | null, previous: number | null | undefined) => {
  const change = deltaOf(field, value, previous ?? null);
  const tone = change && change.tone !== 'neutral' ? classes[change.tone] : '';
  return <span className={`${classes.delta} ${tone}`}>{change?.text ?? '—'}</span>;
};

const valueCell = (
  field: 'billableHours' | 'trialHours' | 'managedHours' | 'expectedRevenue' | 'managedCost',
  format: (value: number) => string,
  row: TenantSummary,
  previous: TenantSummary | undefined,
) => (
  <>
    {format(row[field])}
    {deltaCell(field, row[field], previous?.[field])}
  </>
);

const COLUMNS: Column[] = [
  { key: 'name', label: 'Company', cell: (row) => row.name },
  {
    key: 'utilization',
    label: 'Utilization',
    numeric: true,
    cell: (row, { previous }) => (
      <>
        <span className={classes.utilization}>
          <span className={classes.bar} aria-hidden="true">
            <span className={classes.fill} style={{ width: `${Math.min(100, (row.utilization ?? 0) * 100)}%` }} />
          </span>
          {formatPercent(row.utilization)}
        </span>
        {deltaCell('utilization', row.utilization, previous?.utilization)}
      </>
    ),
  },
  {
    key: 'avgWaitSeconds',
    label: 'Average wait',
    numeric: true,
    cell: (row, { previous }) => (
      <>
        {formatWait(row.avgWaitSeconds)}
        {deltaCell('avgWaitSeconds', row.avgWaitSeconds, previous?.avgWaitSeconds)}
      </>
    ),
  },
  {
    key: 'p95WaitSeconds',
    label: 'p95 wait',
    numeric: true,
    cell: (row, { previous, p95Loading }) => (
      <>
        {p95Loading ? '…' : formatWait(row.p95WaitSeconds)}
        {deltaCell('p95WaitSeconds', row.p95WaitSeconds, previous?.p95WaitSeconds)}
      </>
    ),
  },
  {
    key: 'createdAt',
    label: 'Account created',
    cell: (row) => (row.createdAt ? longDay.format(new Date(row.createdAt)) : '—'),
  },
  {
    key: 'accountStatus',
    label: 'Account status',
    cell: (row) => {
      const status = accountStatusOf(row);
      if (!status) return '—';
      return <span className={`${classes.badge} ${classes[status.tone]}`}>{status.label}</span>;
    },
  },
  { key: 'accountType', label: 'Account type', cell: (row) => accountTypeOf(row) },
  { key: 'billingMethod', label: 'Billing method', cell: (row) => billingMethodOf(row) },
  { key: 'channel', label: 'Channel', cell: (row) => channelLabel(row.channel) },
  {
    key: 'workerHours',
    label: 'Worker hours',
    numeric: true,
    total: 'workerHours',
    cell: (row, { previous }) => (
      <>
        {formatHours(row.workerHours)}
        {deltaCell('workerHours', row.workerHours, previous?.workerHours)}
      </>
    ),
  },
  {
    key: 'billableHours',
    label: 'Billable hours',
    numeric: true,
    total: 'billableHours',
    cell: (row, { previous }) => valueCell('billableHours', formatHours, row, previous),
  },
  {
    key: 'trialHours',
    label: 'Trial hours',
    numeric: true,
    total: 'trialHours',
    cell: (row, { previous }) => valueCell('trialHours', formatHours, row, previous),
  },
  {
    key: 'managedHours',
    label: 'Managed hours',
    numeric: true,
    total: 'managedHours',
    cell: (row, { previous }) => valueCell('managedHours', formatHours, row, previous),
  },
  {
    key: 'notBilledHours',
    label: 'Not billed hours',
    numeric: true,
    total: 'notBilledHours',
    cell: (row, { previous }) => (
      <>
        <span className={showsHours(row.notBilledHours) ? classes.unbilled : undefined}>
          {formatHours(row.notBilledHours)}
        </span>
        {deltaCell('notBilledHours', row.notBilledHours, previous?.notBilledHours)}
      </>
    ),
  },
  {
    key: 'expectedRevenue',
    label: 'Expected revenue',
    numeric: true,
    total: 'expectedRevenue',
    cell: (row, { previous }) => valueCell('expectedRevenue', formatMoney, row, previous),
  },
  {
    key: 'managedCost',
    label: 'Managed cost',
    numeric: true,
    total: 'managedCost',
    cell: (row, { previous }) => valueCell('managedCost', formatMoney, row, previous),
  },
  {
    key: 'busyHours',
    label: 'Busy hours',
    numeric: true,
    total: 'busyHours',
    cell: (row, { previous }) => (
      <>
        {formatHours(row.busyHours)}
        {deltaCell('busyHours', row.busyHours, previous?.busyHours)}
      </>
    ),
  },
  {
    key: 'minWorkers',
    label: 'Min workers',
    numeric: true,
    cell: (row, { previous }) => (
      <>
        {formatWorkers(row.minWorkers)}
        {deltaCell('minWorkers', row.minWorkers, previous?.minWorkers)}
      </>
    ),
  },
  {
    key: 'maxWorkers',
    label: 'Max workers',
    numeric: true,
    cell: (row, { previous }) => (
      <>
        {formatWorkers(row.maxWorkers)}
        {deltaCell('maxWorkers', row.maxWorkers, previous?.maxWorkers)}
      </>
    ),
  },
  {
    key: 'peakWorkers',
    label: 'Peak workers',
    numeric: true,
    cell: (row, { previous }) => (
      <>
        {formatWorkers(row.peakWorkers)}
        {deltaCell('peakWorkers', row.peakWorkers, previous?.peakWorkers)}
      </>
    ),
  },
  {
    key: 'sessionsSucceeded',
    label: 'Successful sessions',
    numeric: true,
    total: 'sessionsSucceeded',
    cell: (row, { previous }) => (
      <>
        {formatCount(row.sessionsSucceeded)}
        {deltaCell('sessionsSucceeded', row.sessionsSucceeded, previous?.sessionsSucceeded)}
      </>
    ),
  },
  {
    key: 'sessionsFailed',
    label: 'Failed sessions',
    numeric: true,
    total: 'sessionsFailed',
    cell: (row, { previous }) => (
      <>
        {formatCount(row.sessionsFailed)}
        {deltaCell('sessionsFailed', row.sessionsFailed, previous?.sessionsFailed)}
      </>
    ),
  },
  {
    key: 'agencyCostCents',
    label: 'Agency session cost',
    numeric: true,
    total: 'agencyCostCents',
    cell: (row, { previous }) => (
      <>
        {formatCostCents(row.agencyCostCents)}
        {deltaCell('agencyCostCents', row.agencyCostCents, previous?.agencyCostCents)}
      </>
    ),
  },
];

const [COMPANY_COLUMN, ...VALUE_COLUMNS] = COLUMNS;
const VALUE_KEYS = VALUE_COLUMNS.map((column) => column.key);

const GROUP_OF: Record<Exclude<SortKey, 'name'>, ColumnGroup> = {
  utilization: 'Queue',
  avgWaitSeconds: 'Queue',
  p95WaitSeconds: 'Queue',
  createdAt: 'Account',
  accountStatus: 'Account',
  accountType: 'Account',
  billingMethod: 'Account',
  channel: 'Account',
  workerHours: 'Hours',
  billableHours: 'Hours',
  trialHours: 'Hours',
  managedHours: 'Hours',
  notBilledHours: 'Hours',
  busyHours: 'Hours',
  expectedRevenue: 'Money',
  managedCost: 'Money',
  agencyCostCents: 'Money',
  minWorkers: 'Workers',
  maxWorkers: 'Workers',
  peakWorkers: 'Workers',
  sessionsSucceeded: 'Sessions',
  sessionsFailed: 'Sessions',
};

const PLATFORM_ONLY: SortKey[] = ['accountType', 'billingMethod', 'channel'];
const AGENCY_ONLY: SortKey[] = ['agencyCostCents'];
/** Shown where the report prices them: our copy, where we host. */
const BILLING_ONLY: SortKey[] = [
  'billableHours',
  'trialHours',
  'managedHours',
  'notBilledHours',
  'expectedRevenue',
  'managedCost',
];

const hiddenColumns = (variant: DashboardVariant, billing: boolean): SortKey[] => [
  ...(variant === 'platform' ? AGENCY_ONLY : PLATFORM_ONLY),
  ...(billing ? [] : BILLING_ONLY),
];

const HOUR_TOTALS: (keyof Totals)[] = [
  'workerHours',
  'billableHours',
  'trialHours',
  'managedHours',
  'notBilledHours',
  'busyHours',
];

function formatTotal(field: keyof Totals, value: number) {
  if (HOUR_TOTALS.includes(field)) return formatHours(value);
  if (field === 'expectedRevenue' || field === 'managedCost') return formatMoney(value);
  if (field === 'agencyCostCents') return formatCostCents(value);
  return formatCount(value);
}

/** The filters a link names, less those this copy of the page does not offer. */
function offeredFilters(filters: Filters, variant: DashboardVariant, channels: string[]): Filters {
  if (variant === 'agency') return { ...filters, segments: [], types: [], methods: [], channels: [] };
  return { ...filters, channels: filters.channels.filter((channel) => channels.includes(channel)) };
}

const NO_SEGMENTS: AccountSegment[] = [];

/**
 * The platform's own count of active companies, measured or not, while nothing
 * but the segment narrows the page; null once anything else does, when only the
 * measured companies that match can be counted.
 */
function platformCount(snapshot: Snapshot, filters: Filters): { companies: number; agencyClients?: number } | null {
  if (!isFiltered(filters)) return { companies: snapshot.companies, agencyClients: snapshot.agencyClients };
  const { segments } = snapshot;
  if (!segments || !filtersBySegmentOnly(filters)) return null;

  return filters.segments.reduce(
    (total, segment) => ({
      companies: total.companies + segments[segment].companies,
      agencyClients: total.agencyClients + segments[segment].agencyClients,
    }),
    { companies: 0, agencyClients: 0 },
  );
}

interface Props {
  data: DashboardData;
  paths: DashboardPaths;
  variant?: DashboardVariant;
  now?: Date;
  timeZone?: string;
}

export default function Dashboard({
  data,
  paths,
  variant = 'platform',
  now = new Date(),
  timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone,
}: Props) {
  const today = todayOf(now);
  const ours = variant === 'platform';
  const workerHourRate = ours ? (data.pricing?.workerHourRate ?? null) : null;
  const billing = workerHourRate !== null;
  const hidden = hiddenColumns(variant, billing);
  const offeredColumns = VALUE_COLUMNS.filter((column) => !hidden.includes(column.key));
  const [chosenHidden, setChosenHidden] = useState(() => readHiddenColumns(variant, VALUE_KEYS));
  const valueColumns = offeredColumns.filter((column) => !chosenHidden.includes(column.key));
  const channels = useMemo(() => channelChoices(data.tenants), [data.tenants]);
  const defaultSegments = ours ? DEFAULT_SEGMENTS : NO_SEGMENTS;
  const [initial] = useState(() => viewFromSearch(window.location.search, today, defaultSegments));
  const [grain, setGrain] = useState<Grain>(initial.grain);
  const [chosenPeriod, setChosenPeriod] = useState<string | null>(initial.period);
  const [custom, setCustom] = useState<DayRange>(initial.custom);
  const [compareWith, setCompareWith] = useState<CompareWith>(initial.compareWith);
  const [filters, setFilters] = useState<Filters>(() => offeredFilters(initial.filters, variant, channels));
  const [sort, setSort] = useState<Sort>(() =>
    hidden.includes(initial.sort.key) || chosenHidden.includes(initial.sort.key) ? DEFAULT_SORT : initial.sort,
  );
  const [opened, setOpened] = useState<TenantSummary | null>(null);
  const closeDetail = useCallback(() => setOpened(null), []);

  useEffect(() => writeHiddenColumns(variant, chosenHidden), [variant, chosenHidden]);

  const chooseHidden = (next: SortKey[]) => {
    setChosenHidden(next);
    if (next.includes(sort.key)) setSort(DEFAULT_SORT);
  };

  useEffect(() => {
    const timer = setTimeout(() => {
      const search = searchOfView({ grain, period: chosenPeriod, custom, compareWith, filters, sort }, defaultSegments);
      if (search === window.location.search) return;
      const { pathname, hash } = window.location;
      // Turbo keeps its restoration id in the entry's state; without it Back no longer restores the page.
      window.history.replaceState(window.history.state, '', `${pathname}${search}${hash}`);
    }, URL_WRITE_DELAY_MS);
    return () => clearTimeout(timer);
  }, [grain, chosenPeriod, custom, compareWith, filters, sort, defaultSegments]);

  const rate = workerHourRate ?? 0;
  const underWay = useMemo(() => dayUnderWay(data.measuredThrough), [data.measuredThrough]);

  const view = useMemo(() => {
    const lastDataDay = data.days.reduce((last, row) => (row.day > last ? row.day : last), '');
    let periods: string[] = [];
    let period = '';
    let range: DayRange;

    if (grain === 'custom') {
      range = custom.start <= custom.end ? custom : { start: custom.end, end: custom.start };
    } else {
      periods = periodsFor(grain, data.days);
      const current = periodOf(grain, today);
      period =
        chosenPeriod && periods.includes(chosenPeriod)
          ? chosenPeriod
          : periods.includes(current)
            ? current
            : (periods[0] ?? current);
      range = rangeOf(grain, period);
    }

    const rows = summarize(data.days, data.tenants, range, data.agencyCosts, rate);
    const dataStart = rows.reduce((first, row) => (!first || row.firstDay < first ? row.firstDay : first), '');
    const dataEnd =
      grain === 'custom' ? lastDataDay : rows.reduce((last, row) => (row.lastDay > last ? row.lastDay : last), '');
    const lastWholeDay = underWay ? addDays(underWay.day, -1) : lastDataDay || today;
    const latestStart = latestCompareStart(range, dataEnd || range.end, lastWholeDay);
    const chosen =
      typeof compareWith === 'object' && compareWith.start > latestStart ? { start: latestStart } : compareWith;
    const comparison = rows.length ? comparisonRange(grain, range, dataEnd, chosen) : null;
    const compared = !!comparison && data.days.some((row) => row.day >= comparison.start && row.day <= comparison.end);

    return {
      periods,
      period,
      range,
      rows,
      dataStart,
      dataEnd,
      latestStart,
      comparison,
      /** Whether anything was measured on the days compared with. */
      compared,
      cut: comparison && compared ? comparisonCut(range, dataEnd, comparison, underWay) : null,
    };
  }, [data, grain, chosenPeriod, custom, compareWith, today, rate, underWay]);

  const hasData = data.days.length > 0;
  const currentP95 = useTenantP95(paths.base, hasData ? view.range : null);
  const previousP95 = useTenantP95(paths.base, view.compared ? view.comparison : null, view.cut?.hours);
  const firstHours = useFirstHours(paths.base, view.cut);
  const previous = useMemo(() => {
    if (!view.comparison) return null;
    let { days, agencyCosts } = data;
    if (view.cut) {
      if (firstHours?.status !== 'ready') return null;
      days = withDay(days, view.cut.day, firstHours.data.days);
      agencyCosts = withDay(agencyCosts ?? [], view.cut.day, firstHours.data.agencyCosts ?? []);
    }
    return { days, rows: summarize(days, data.tenants, view.comparison, agencyCosts, rate) };
  }, [data, view.comparison, view.cut, firstHours, rate]);
  const rows = useMemo(
    () => withP95(view.rows, currentP95.status === 'ready' ? currentP95.p95 : undefined),
    [view.rows, currentP95],
  );
  const previousByTenant = useMemo(() => {
    const p95 = previousP95.status === 'ready' ? previousP95.p95 : undefined;
    return new Map(withP95(previous?.rows ?? [], p95).map((row) => [row.tenantId, row]));
  }, [previous, previousP95]);

  const filtering = isFiltered(filters);
  const filtered = useMemo(() => filterRows(rows, filters), [rows, filters]);
  const totals = useMemo(() => totalsOf(filtered), [filtered]);
  const previousTotals = useMemo(() => totalsOf(filterRows(previous?.rows ?? [], filters)), [previous, filters]);
  const workers = useMemo(
    () => workersOf(data.days, view.range, new Set(filtered.map((row) => row.tenantId))),
    [data.days, view.range, filtered],
  );
  const previousWorkers = useMemo(() => {
    if (!view.comparison || !previous) return null;
    const companies = new Set(filterRows(previous.rows, filters).map((row) => row.tenantId));
    return workersOf(previous.days, view.comparison, companies);
  }, [view.comparison, previous, filters]);
  const splitByChannel = ours && channels.length > 1;
  const channelWorkers = useMemo(() => {
    if (!splitByChannel) return null;
    const { direct, agencies } = byChannel(filtered);
    const idsOf = (rows: TenantSummary[]) => new Set(rows.map((row) => row.tenantId));
    return {
      direct: workersOf(data.days, view.range, idsOf(direct)),
      agencies: workersOf(data.days, view.range, idsOf(agencies)),
    };
  }, [splitByChannel, filtered, data.days, view.range]);

  const visible = useMemo(() => {
    const direction = sort.direction === 'ascending' ? 1 : -1;
    return [...filtered].sort((a, b) => {
      const left = sortValue(a, sort.key);
      const right = sortValue(b, sort.key);
      const order =
        typeof left === 'number' && typeof right === 'number'
          ? left - right
          : String(left).localeCompare(String(right));
      return order * direction;
    });
  }, [filtered, sort]);

  const latestClass = useMemo(() => {
    const latest = new Map<number, BillingClass>();
    for (const row of data.days) latest.set(row.companyId, row.billingClass);
    return latest;
  }, [data.days]);

  const unbilledAmong = (ids: number[]) =>
    ids.filter((id) => {
      const latest = latestClass.get(id);
      return latest !== undefined && UNBILLED.includes(latest);
    }).length;
  const counted = platformCount(data.snapshot, filters);
  const countedTenants = filtering
    ? data.tenants.filter((tenant) => !!tenant.accountSegment && filters.segments.includes(tenant.accountSegment))
    : data.tenants;
  const companies = counted
    ? {
        count: counted.companies,
        accounts: countedTenants,
        unbilled: unbilledAmong(filtering ? countedTenants.map((tenant) => tenant.id) : Array.from(latestClass.keys())),
        channels:
          counted.agencyClients === undefined
            ? undefined
            : { direct: counted.companies - counted.agencyClients, agencies: counted.agencyClients },
      }
    : {
        count: filtered.length,
        accounts: filtered,
        unbilled: unbilledAmong(filtered.map((row) => row.tenantId)),
      };

  const comparing = firstHours?.status === 'loading';
  const tiles = (
    <>
      <Tiles
        variant={variant}
        snapshot={data.snapshot}
        companies={companies}
        filtered={filtering}
        rows={filtered}
        totals={totals}
        previous={previousTotals}
        workers={workers}
        previousWorkers={previousWorkers}
        comparing={comparing}
        channelWorkers={channelWorkers}
        billing={billing}
      />
      {workerHourRate !== null && totals && (
        <BillingTiles
          rows={filtered}
          totals={totals}
          previous={previousTotals}
          comparing={comparing}
          workerHourRate={workerHourRate}
          splitByChannel={splitByChannel}
        />
      )}
    </>
  );

  if (!data.days.length) {
    return (
      <div className={classes.root}>
        {tiles}
        <p className={classes.empty}>
          No usage has been measured yet. Each hour is measured ten minutes after it closes.
        </p>
      </div>
    );
  }

  const index = view.periods.indexOf(view.period);
  const current = grain === 'custom' ? '' : periodOf(grain, today);

  let span = 'No activity in this period';
  if (view.rows.length) {
    span = spanOf(grain === 'custom' ? view.range : { start: view.dataStart, end: view.dataEnd });
    if (grain === 'custom') span += ' · custom range';
    else if (grain === 'day' && underWay?.day === view.period) span += ` · to date (${underWay.hours} of 24 hours)`;
    else if (grain !== 'day' && view.period === current) span += ' · to date';
    const shown = filtering ? `${filtered.length} of ${view.rows.length}` : `${view.rows.length}`;
    span += ` · ${shown} ${view.rows.length === 1 ? 'company' : 'companies'}`;
  }
  let compare = '';
  if (view.comparison) {
    compare = view.compared
      ? `Change vs ${spanOf(view.comparison)}`
      : `No data to compare with (${spanOf(view.comparison)})`;
    if (view.cut) compare += `, up to ${String(view.cut.hours).padStart(2, '0')}:00 UTC`;
  }

  const chooseComparison = (choice: string) => {
    if (choice === 'custom') setCompareWith({ start: view.comparison?.start ?? view.latestStart });
    else setCompareWith(choice === 'lastWeek' ? 'lastWeek' : 'previous');
  };
  let comparisonChoice = typeof compareWith === 'object' ? 'custom' : compareWith;
  if (comparisonChoice === 'lastWeek' && grain !== 'day') comparisonChoice = 'previous';

  const toggleSort = (key: SortKey) =>
    setSort((was) =>
      was.key === key
        ? { key, direction: was.direction === 'ascending' ? 'descending' : 'ascending' }
        : { key, direction: key === 'name' ? 'ascending' : 'descending' },
    );

  const measured = data.measuredThrough
    ? `Measured through ${instant.format(new Date(data.measuredThrough))} UTC.`
    : '';

  const footerCell = (totals: Totals, column: Column) => {
    const field = column.total;
    if (!field) return <td key={column.key} />;
    return (
      <td key={column.key} className={classes.number}>
        {formatTotal(field, totals[field])}
        {deltaCell(field, totals[field], previousTotals?.[field])}
      </td>
    );
  };

  return (
    <div className={classes.root}>
      <div className={classes.toolbar}>
        <div className={classes.segmented} role="group" aria-label="Period length">
          {GRAINS.map((option) => (
            <button
              key={option.grain}
              type="button"
              className={classes.segment}
              aria-pressed={grain === option.grain}
              onClick={() => {
                setGrain(option.grain);
                setChosenPeriod(null);
                // A chosen start was for a period of another length.
                if (typeof compareWith === 'object') setCompareWith('previous');
              }}
            >
              {option.label}
            </button>
          ))}
        </div>

        {grain === 'custom' ? (
          <div className={classes.dates}>
            <label className={classes.field}>
              From
              <input
                type="date"
                value={custom.start}
                max={today}
                onChange={(event) => event.target.value && setCustom({ ...custom, start: event.target.value })}
              />
            </label>
            <label className={classes.field}>
              To
              <input
                type="date"
                value={custom.end}
                max={today}
                onChange={(event) => event.target.value && setCustom({ ...custom, end: event.target.value })}
              />
            </label>
          </div>
        ) : (
          <div className={classes.periodNav}>
            <button
              type="button"
              className={classes.navButton}
              aria-label="Previous period"
              disabled={index < 0 || index >= view.periods.length - 1}
              onClick={() => setChosenPeriod(view.periods[index + 1])}
            >
              ‹
            </button>
            <select
              className={classes.select}
              aria-label="Period"
              value={view.period}
              onChange={(event) => setChosenPeriod(event.target.value)}
            >
              {view.periods.map((period) => (
                <option key={period} value={period}>
                  {periodLabel(grain, period, current)}
                </option>
              ))}
            </select>
            <button
              type="button"
              className={classes.navButton}
              aria-label="Next period"
              disabled={index <= 0}
              onClick={() => setChosenPeriod(view.periods[index - 1])}
            >
              ›
            </button>
          </div>
        )}

        <div className={classes.dates}>
          <label className={classes.field}>
            Compare with
            <select
              className={classes.select}
              value={comparisonChoice}
              onChange={(event) => chooseComparison(event.target.value)}
            >
              <option value="previous">{PREVIOUS_LABELS[grain]}</option>
              {grain === 'day' && <option value="lastWeek">Same weekday, previous week</option>}
              <option value="custom">Custom</option>
            </select>
          </label>
          {typeof compareWith === 'object' && (
            <label className={classes.field}>
              {grain === 'day' ? 'On' : 'Starting'}
              <input
                type="date"
                value={view.comparison?.start ?? compareWith.start}
                max={view.latestStart}
                onChange={(event) => event.target.value && setCompareWith({ start: event.target.value })}
              />
            </label>
          )}
        </div>

        <input
          type="search"
          className={classes.search}
          aria-label="Search companies"
          placeholder="Search companies"
          value={filters.query}
          onChange={(event) => setFilters({ ...filters, query: event.target.value })}
        />
      </div>

      <div className={classes.filterRow}>
        <FilterBar filters={filters} today={today} variant={variant} channels={channels} onChange={setFilters} />
        <ColumnPicker
          columns={offeredColumns.map((column) => ({
            key: column.key,
            label: column.label,
            group: GROUP_OF[column.key as Exclude<SortKey, 'name'>],
          }))}
          hidden={chosenHidden}
          onChange={chooseHidden}
        />
      </div>

      <p className={classes.span}>{span}</p>
      {compare && <p className={classes.compare}>{compare}</p>}
      {firstHours?.status === 'failed' && (
        <p className={classes.compare} role="alert">
          The figures to compare with could not be loaded; reload the page to try again.
        </p>
      )}
      {currentP95.status === 'failed' && (
        <p className={classes.compare} role="alert">
          The p95 wait could not be loaded; reload the page to try again.
        </p>
      )}

      {tiles}

      <h2 className={classes.sectionTitle}>Companies</h2>

      <div className={classes.tableWrap}>
        <table className={classes.table}>
          <thead>
            <tr>
              {[COMPANY_COLUMN, ...valueColumns].map((column) => (
                <th key={column.key} aria-sort={sort.key === column.key ? sort.direction : 'none'}>
                  <button type="button" onClick={() => toggleSort(column.key)}>
                    {column.label}
                  </button>
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {visible.length === 0 ? (
              <tr>
                <td colSpan={valueColumns.length + 1} className={classes.emptyRow}>
                  {filtering ? 'No companies match the search and filters.' : 'No company activity in this period.'}
                </td>
              </tr>
            ) : (
              visible.map((row) => {
                const context = {
                  previous: previousByTenant.get(row.tenantId),
                  p95Loading: currentP95.status === 'loading',
                };
                return (
                  <tr key={row.tenantId}>
                    <th scope="row" className={classes.tenant}>
                      <button type="button" className={classes.tenantButton} onClick={() => setOpened(row)}>
                        {COMPANY_COLUMN.cell(row, context)}
                      </button>
                    </th>
                    {valueColumns.map((column) => (
                      <td key={column.key} className={column.numeric ? classes.number : undefined}>
                        {column.cell(row, context)}
                      </td>
                    ))}
                  </tr>
                );
              })
            )}
          </tbody>
          {totals && (
            <tfoot>
              <tr>
                <th scope="row">{filtering ? 'Total, companies shown' : 'Total, all companies'}</th>
                {valueColumns.map((column) => footerCell(totals, column))}
              </tr>
            </tfoot>
          )}
        </table>
      </div>

      <details className={classes.legend}>
        <summary>How to read this dashboard</summary>

        <h3>Metrics</h3>
        <dl>
          <dt>Worker hours</dt>
          <dd>
            The capacity a company was offered — its worker limit over time, which is what a paying company is billed
            for. For the time a company has no limit they are its busy hours, so that time shows as fully used.
          </dd>
          {workerHourRate !== null && (
            <>
              <dt>Billable hours</dt>
              <dd>
                The hours Stripe and AWS Marketplace took from the meter, the last usage of a subscription that ended
                included: only the time a payer was billed for. AWS rounds each hour down to whole minutes and Stripe a
                bill down to whole hours, so a bill can come out slightly lower.
              </dd>
              <dt>Trial, managed and not billed hours</dt>
              <dd>
                The rest of the worker hours, by the billing class of each hour: on a trial, managed by Aixle, or not
                billed. Not billed is a company running free without being managed, which should never happen. The part
                of an hour before a company started paying is trial. With billable hours they add up to the worker
                hours.
              </dd>
              <dt>Expected revenue</dt>
              <dd>
                Billable hours at the list price of {formatMoney(workerHourRate)} a worker-hour, gross: what customers
                are charged, before the AWS Marketplace listing fee. It is what we expect to charge, to set against what
                Stripe and AWS report; a gap is a reason to look, not an error.
              </dd>
              <dt>Managed cost</dt>
              <dd>
                Managed hours at the same list price: what the capacity we give away is worth. It is not part of
                expected revenue.
              </dd>
            </>
          )}
          <dt>Busy hours</dt>
          <dd>The time its workers actually held a session.</dd>
          <dt>Utilization</dt>
          <dd>Busy ÷ worker hours.</dd>
          <dt>Min / Max workers</dt>
          <dd>The limit (∞ when none was set).</dd>
          <dt>Peak workers</dt>
          <dd>The most held at once.</dd>
          <dt>Average workers (tiles)</dt>
          {ours ? (
            <dd>
              The workers offered over the period&apos;s measured hours, which is what an invoice charges for, split by
              each day&apos;s billing class. A company with no limit is offered none, so it counts at its peak workers.
            </dd>
          ) : (
            <dd>
              The workers offered over the period&apos;s measured hours. A company with no limit is offered none, so it
              counts at its peak workers.
            </dd>
          )}
          <dt>Wait time / p95 wait</dt>
          <dd>
            How long a session queued before a worker took it. 95% of the period&apos;s sessions started within the p95
            wait.
          </dd>
          {!ours && (
            <>
              <dt>Agency session cost</dt>
              <dd>The model cost of the sessions your own people ran in the client, by the UTC day each started.</dd>
            </>
          )}
        </dl>

        <h3>Company attributes</h3>
        <dl>
          {ours ? (
            <>
              <dt>Account status, type and billing method</dt>
              <dd>Each company&apos;s as it stands now, whatever the period.</dd>
              <dt>No billing method (—)</dt>
              <dd>Nobody invoices the company: it is managed by Aixle, not paying yet, or self-hosted.</dd>
              <dt>Segment</dt>
              <dd>
                Customer, Internal (our own accounts) or Partner, set on the company&apos;s record. An internal or
                partner account in good standing reads Active Internal or Active Partner; one whose billing stopped
                shows why.
              </dd>
              <dt>Pending Deletion</dt>
              <dd>Nobody can sign in to the company, and it is deleted on the day its record shows.</dd>
              <dt>Channel</dt>
              <dd>The agency the company is a client of now, or Direct.</dd>
            </>
          ) : (
            <>
              <dt>Account status</dt>
              <dd>Each client&apos;s as it stands now, whatever the period.</dd>
            </>
          )}
          <dt>Account created</dt>
          <dd>The UTC day the company was created.</dd>
        </dl>

        <h3>Filters and totals</h3>
        <ul>
          <li>The search and the filters narrow the table, its total and the tiles to the companies that match.</li>
          {ours ? (
            <>
              <li>
                The page opens on customers only. Clear the Segment filter to count our own accounts and partners too.
              </li>
              <li>People and Projects always count the whole platform.</li>
              {splitByChannel && (
                <li>
                  Direct and Agencies under a tile split its figure between the companies that came to us directly and
                  those that are an agency&apos;s clients now, every agency together.
                </li>
              )}
              <li>
                “Not billed” in the Companies and Average workers tiles counts companies, or their workers, that run
                free without being managed, which should never happen.
              </li>
            </>
          ) : (
            <li>People and Projects always count all your clients.</li>
          )}
        </ul>

        <h3>Periods and comparison</h3>
        <ul>
          <li>Days are UTC.</li>
          <li>Weeks run Monday to Sunday.</li>
          <li>
            The small figure under each value is the change from the period named under the dates: the one before,
            unless Compare with says otherwise.
          </li>
          <li>A custom comparison starts on the day you choose and is as long as the period.</li>
          <li>
            A period still in progress is compared with the same number of days, the last of them up to the same hour.
          </li>
          {!ours && <li>A client counts only for the days it was your client.</li>}
        </ul>
      </details>

      <p className={classes.note}>
        {measured} Open a company for its queue in detail: wait percentiles, how many were already waiting, its projects
        and its hours.
      </p>

      {opened && (
        <CompanyDetail
          key={`${opened.tenantId}:${view.range.start}:${view.range.end}`}
          paths={paths}
          variant={variant}
          tenant={opened}
          range={view.range}
          span={spanOf(view.range)}
          timeZone={timeZone}
          onClose={closeDetail}
        />
      )}
    </div>
  );
}
