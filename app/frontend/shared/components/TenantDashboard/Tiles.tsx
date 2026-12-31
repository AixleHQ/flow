import type { ReactNode } from 'react';

import { formatCostCents } from 'shared/lib/formatUsage';

import {
  byChannel,
  deltaOf,
  workerTotal,
  type ByChannel,
  type ChangeField,
  type TenantSummary,
  type Totals,
  type Workers,
} from './aggregate';
import classes from './Dashboard.module.css';
import { formatAverageWorkers, formatCount, formatHours, formatMoney, formatPercent, showsHours } from './format';
import type { AccountStatus, AccountType, BillingMethod, DashboardVariant, Snapshot } from './types';

interface Account {
  accountStatus: AccountStatus | null;
  accountType: AccountType | null;
  billingMethod: BillingMethod | null;
  channel?: string | null;
}

interface Props {
  variant: DashboardVariant;
  snapshot: Snapshot;
  /**
   * The companies the Companies tile counts, split by the same account columns
   * as the table, and how many ran their latest hour unbilled.
   */
  /** `channels` is the split of `count` where it covers companies `accounts` lacks: those not measured yet. */
  companies: { count: number; accounts: Account[]; unbilled: number; channels?: ByChannel<number> };
  /** Whether filters narrow the tiles; People and Projects always count every company of the report. */
  filtered: boolean;
  rows: TenantSummary[];
  totals: Totals | null;
  previous: Totals | null;
  workers: Workers | null;
  previousWorkers: Workers | null;
  /** While the figures compared with are on their way. */
  comparing: boolean;
  /**
   * Ours, once a company in the report came through an agency: the workers of the
   * companies that came directly and of the agencies' clients. Null leaves every
   * tile unsplit.
   */
  channelWorkers: ByChannel<Workers | null> | null;
  /** Where the report prices what we bill: the Worker hours tile then names its billing split. */
  billing: boolean;
}

interface TileProps {
  label: string;
  value: string;
  delta?: { field: ChangeField; current: number; previous: number | null | undefined };
  /** Holds the change's place while the figure compared with is on its way. */
  comparing?: boolean;
  /** The figure by who invoices it: Stripe and AWS Marketplace. */
  providers?: string;
  channels?: ByChannel<string>;
  children?: ReactNode;
}

function Tile({ label, value, delta, comparing, providers, channels, children }: TileProps) {
  const change = delta ? deltaOf(delta.field, delta.current, delta.previous ?? null) : null;
  const tone = change && change.tone !== 'neutral' ? classes[change.tone] : '';
  return (
    <section className={classes.tile} aria-label={label}>
      <h2 className={classes.tileLabel}>{label}</h2>
      <p className={classes.tileValue}>{value}</p>
      {change && <p className={`${classes.delta} ${tone}`}>{change.text}</p>}
      {comparing && !change && <p className={classes.delta}>…</p>}
      {children && <p className={classes.tileNote}>{children}</p>}
      {providers && <p className={classes.tileChannels}>{providers}</p>}
      {channels && (
        <p className={classes.tileChannels}>{`Direct ${channels.direct} · Agencies ${channels.agencies}`}</p>
      )}
    </section>
  );
}

const sumOf = (rows: TenantSummary[], pick: (row: TenantSummary) => number) =>
  rows.reduce((total, row) => total + pick(row), 0);

type AccountGroup =
  | 'paying'
  | 'active'
  | 'trial'
  | 'trial expired'
  | 'pending'
  | 'locked'
  | 'canceled'
  | 'managed'
  | 'internal'
  | 'partner';

const ACCOUNT_GROUPS: AccountGroup[] = [
  'paying',
  'active',
  'trial',
  'trial expired',
  'pending',
  'locked',
  'canceled',
  'managed',
  'internal',
  'partner',
];

const GROUP_BY_STATUS: Partial<Record<AccountStatus, AccountGroup>> = {
  trial_active: 'trial',
  trial_expired: 'trial expired',
  pending_activation: 'pending',
  locked_nonpayment: 'locked',
  canceled: 'canceled',
};

// Ours and partners' are counted apart from the customers, whoever pays for them.
const SEGMENT_GROUPS: Partial<Record<AccountStatus, AccountGroup>> = {
  active_internal: 'internal',
  active_partner: 'partner',
};

const WORKER_GROUPS = ['paying', 'trial', 'managed'] as const;

// An active customer nobody invoices is not paying, whatever its status says:
// every company of a self-hosted installation reads that way. An agency's copy
// does not say who invoices a client, so there an active one is only active.
function groupOf(
  { accountStatus, accountType, billingMethod }: Account,
  variant: DashboardVariant,
): AccountGroup | null {
  if (!accountStatus || accountStatus === 'inactive' || accountStatus === 'pending_deletion') return null;
  if (SEGMENT_GROUPS[accountStatus]) return SEGMENT_GROUPS[accountStatus];
  if (variant === 'agency' && accountStatus === 'active_customer') return 'active';
  if (accountType === 'managed') return 'managed';
  if (accountStatus === 'active_customer') return billingMethod ? 'paying' : null;
  return GROUP_BY_STATUS[accountStatus] ?? null;
}

/** The platform's size as it stands, then what the selected period used. */
export default function Tiles({
  variant,
  snapshot,
  companies,
  filtered,
  rows,
  totals,
  previous,
  workers,
  previousWorkers,
  comparing,
  channelWorkers,
  billing,
}: Props) {
  const ours = variant === 'platform';
  const everyCompany = ours ? 'all companies' : 'all clients';
  const groups = companies.accounts.map((account) => groupOf(account, variant));
  const split = ACCOUNT_GROUPS.flatMap((group) => {
    const n = groups.filter((each) => each === group).length;
    return n ? [`${n} ${group}`] : [];
  });
  const { unbilled } = companies;
  const freeBusy = rows.filter((row) => row.billingClass !== 'paying').reduce((sum, row) => sum + row.busyHours, 0);
  const sessions = totals ? totals.sessionsSucceeded + totals.sessionsFailed : 0;
  const averageWorkers = workers ? workerTotal(workers) : null;
  const workerSplit = workers
    ? WORKER_GROUPS.flatMap((group) => (workers[group] > 0 ? [`${formatAverageWorkers(workers[group])} ${group}`] : []))
    : [];
  let workerNote = averageWorkers ? 'offered on average' : 'no workers offered';
  if (ours) workerNote = workerSplit.join(' · ') || 'no workers offered';

  const accountsByChannel = channelWorkers && byChannel(companies.accounts);
  const rowsByChannel = channelWorkers && totals ? byChannel(rows) : null;
  const splitOf = (pick: (row: TenantSummary) => number, format: (value: number) => string) =>
    rowsByChannel
      ? { direct: format(sumOf(rowsByChannel.direct, pick)), agencies: format(sumOf(rowsByChannel.agencies, pick)) }
      : undefined;
  const workersOfChannel = (split: Workers | null) => formatAverageWorkers(split ? workerTotal(split) : 0);

  return (
    <div className={`${classes.tiles} ${classes.summaryTiles} ${ours ? '' : classes.eightTiles}`}>
      <Tile
        label="Companies"
        value={formatCount(companies.count)}
        channels={
          accountsByChannel
            ? {
                direct: formatCount(companies.channels?.direct ?? accountsByChannel.direct.length),
                agencies: formatCount(companies.channels?.agencies ?? accountsByChannel.agencies.length),
              }
            : undefined
        }
      >
        {split.join(' · ') || (filtered ? 'none match the filters' : 'none measured yet')}
        {ours && unbilled > 0 && <span className={classes.bad}> · {unbilled} not billed</span>}
      </Tile>
      <Tile label="People" value={formatCount(snapshot.members)}>
        {filtered ? `active members, ${everyCompany}` : 'active members'}
      </Tile>
      <Tile label="Projects" value={formatCount(snapshot.projects)}>
        {filtered ? `active projects, ${everyCompany}` : 'active projects'}
      </Tile>
      <Tile
        label="Average workers"
        value={averageWorkers === null ? '—' : formatAverageWorkers(averageWorkers)}
        comparing={comparing}
        delta={
          averageWorkers === null
            ? undefined
            : {
                field: 'averageWorkers',
                current: averageWorkers,
                previous: previousWorkers ? workerTotal(previousWorkers) : null,
              }
        }
        channels={
          channelWorkers && workers
            ? {
                direct: workersOfChannel(channelWorkers.direct),
                agencies: workersOfChannel(channelWorkers.agencies),
              }
            : undefined
        }
      >
        {workerNote}
        {ours && workers && workers.unbilled > 0 && (
          <span className={classes.bad}> · {formatAverageWorkers(workers.unbilled)} not billed</span>
        )}
      </Tile>
      <Tile
        label="Worker hours"
        value={totals ? formatHours(totals.workerHours) : '—'}
        comparing={comparing}
        delta={
          totals ? { field: 'workerHours', current: totals.workerHours, previous: previous?.workerHours } : undefined
        }
        channels={splitOf((row) => row.workerHours, formatHours)}
      >
        {ours && billing && totals ? (
          <>
            {`${formatHours(totals.billableHours)} billable · ${formatHours(totals.trialHours)} trial · ${formatHours(totals.managedHours)} managed`}
            {showsHours(totals.notBilledHours) && (
              <span className={classes.bad}> · {formatHours(totals.notBilledHours)} not billed</span>
            )}
          </>
        ) : (
          'capacity offered by worker limits'
        )}
      </Tile>
      <Tile
        label="Busy hours"
        value={totals ? formatHours(totals.busyHours) : '—'}
        comparing={comparing}
        delta={totals ? { field: 'busyHours', current: totals.busyHours, previous: previous?.busyHours } : undefined}
        channels={splitOf((row) => row.busyHours, formatHours)}
      >
        {ours && totals && totals.busyHours > 0
          ? `${formatPercent(freeBusy / totals.busyHours)} not on a paid plan`
          : 'workers actually running'}
      </Tile>
      <Tile
        label="Successful sessions"
        value={totals ? formatCount(totals.sessionsSucceeded) : '—'}
        comparing={comparing}
        delta={
          totals
            ? { field: 'sessionsSucceeded', current: totals.sessionsSucceeded, previous: previous?.sessionsSucceeded }
            : undefined
        }
        channels={splitOf((row) => row.sessionsSucceeded, formatCount)}
      >
        {sessions > 0
          ? `${formatCount(totals?.sessionsFailed ?? 0)} failed (${formatPercent((totals?.sessionsFailed ?? 0) / sessions)})`
          : 'no sessions ended'}
      </Tile>
      {!ours && (
        <Tile
          label="Agency session cost"
          value={totals ? formatCostCents(totals.agencyCostCents) : '—'}
          comparing={comparing}
          delta={
            totals
              ? { field: 'agencyCostCents', current: totals.agencyCostCents, previous: previous?.agencyCostCents }
              : undefined
          }
        >
          model cost of the sessions your people ran
        </Tile>
      )}
    </div>
  );
}

interface BillingProps {
  rows: TenantSummary[];
  totals: Totals;
  previous: Totals | null;
  comparing: boolean;
  /** The list price, in US dollars, of one worker-hour. */
  workerHourRate: number;
  /** Whether a company in the report came through an agency, which splits the tiles as the others are. */
  splitByChannel: boolean;
}

/** Ours, where we host: what the period billed, what that is worth, and what we gave away. */
export function BillingTiles({ rows, totals, previous, comparing, workerHourRate, splitByChannel }: BillingProps) {
  const rowsByChannel = splitByChannel ? byChannel(rows) : null;
  const splitOf = (pick: (row: TenantSummary) => number, format: (value: number) => string) =>
    rowsByChannel
      ? { direct: format(sumOf(rowsByChannel.direct, pick)), agencies: format(sumOf(rowsByChannel.agencies, pick)) }
      : undefined;
  const money = (hours: number) => formatMoney(hours * workerHourRate);

  return (
    <div className={`${classes.tiles} ${classes.summaryTiles}`} role="group" aria-label="Billing">
      <Tile
        label="Billable hours"
        value={formatHours(totals.billableHours)}
        comparing={comparing}
        delta={{ field: 'billableHours', current: totals.billableHours, previous: previous?.billableHours }}
        providers={`Stripe ${formatHours(totals.stripeHours)} · AWS ${formatHours(totals.awsHours)}`}
        channels={splitOf((row) => row.billableHours, formatHours)}
      >
        sent to Stripe and AWS Marketplace
      </Tile>
      <Tile
        label="Expected revenue"
        value={formatMoney(totals.expectedRevenue)}
        comparing={comparing}
        delta={{ field: 'expectedRevenue', current: totals.expectedRevenue, previous: previous?.expectedRevenue }}
        providers={`Stripe ${money(totals.stripeHours)} · AWS ${money(totals.awsHours)}`}
        channels={splitOf((row) => row.expectedRevenue, formatMoney)}
      >
        {`gross, at ${formatMoney(workerHourRate)} a worker-hour`}
      </Tile>
      <Tile
        label="Managed cost"
        value={formatMoney(totals.managedCost)}
        comparing={comparing}
        delta={{ field: 'managedCost', current: totals.managedCost, previous: previous?.managedCost }}
        channels={splitOf((row) => row.managedCost, formatMoney)}
      >
        {`${formatHours(totals.managedHours)} managed hours at list price`}
      </Tile>
    </div>
  );
}
