import type { ReactNode } from 'react';

import { deltaOf, workerTotal, type ChangeField, type TenantSummary, type Totals, type Workers } from './aggregate';
import classes from './Dashboard.module.css';
import { formatAverageWorkers, formatCount, formatHours, formatPercent } from './format';
import type { AccountStatus, AccountType, BillingMethod, DashboardVariant, Snapshot } from './types';

interface Account {
  accountStatus: AccountStatus | null;
  accountType: AccountType | null;
  billingMethod: BillingMethod | null;
}

interface Props {
  variant: DashboardVariant;
  snapshot: Snapshot;
  /**
   * The companies the Companies tile counts, split by the same account columns
   * as the table, and how many ran their latest hour unbilled.
   */
  companies: { count: number; accounts: Account[]; unbilled: number };
  /** Whether filters narrow the tiles; People and Projects always count every company of the report. */
  filtered: boolean;
  rows: TenantSummary[];
  totals: Totals | null;
  previous: Totals | null;
  workers: Workers | null;
  previousWorkers: Workers | null;
}

interface TileProps {
  label: string;
  value: string;
  delta?: { field: ChangeField; current: number; previous: number | null | undefined };
  children?: ReactNode;
}

function Tile({ label, value, delta, children }: TileProps) {
  const change = delta ? deltaOf(delta.field, delta.current, delta.previous ?? null) : null;
  const tone = change && change.tone !== 'neutral' ? classes[change.tone] : '';
  return (
    <section className={classes.tile} aria-label={label}>
      <h2 className={classes.tileLabel}>{label}</h2>
      <p className={classes.tileValue}>{value}</p>
      {change && <p className={`${classes.delta} ${tone}`}>{change.text}</p>}
      {children && <p className={classes.tileNote}>{children}</p>}
    </section>
  );
}

type AccountGroup = 'paying' | 'active' | 'trial' | 'trial expired' | 'pending' | 'locked' | 'canceled' | 'managed';

const ACCOUNT_GROUPS: AccountGroup[] = [
  'paying',
  'active',
  'trial',
  'trial expired',
  'pending',
  'locked',
  'canceled',
  'managed',
];

const GROUP_BY_STATUS: Partial<Record<AccountStatus, AccountGroup>> = {
  trial_active: 'trial',
  trial_expired: 'trial expired',
  pending_activation: 'pending',
  locked_nonpayment: 'locked',
  canceled: 'canceled',
};

const WORKER_GROUPS = ['paying', 'trial', 'managed'] as const;

// An active customer nobody invoices is not paying, whatever its status says:
// every company of a self-hosted installation reads that way. An agency's copy
// does not say who invoices a client, so there an active one is only active.
function groupOf(
  { accountStatus, accountType, billingMethod }: Account,
  variant: DashboardVariant,
): AccountGroup | null {
  if (!accountStatus || accountStatus === 'inactive') return null;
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

  return (
    <div className={`${classes.tiles} ${classes.summaryTiles}`}>
      <Tile label="Companies" value={formatCount(companies.count)}>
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
        delta={
          averageWorkers === null
            ? undefined
            : {
                field: 'averageWorkers',
                current: averageWorkers,
                previous: previousWorkers ? workerTotal(previousWorkers) : null,
              }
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
        delta={
          totals ? { field: 'workerHours', current: totals.workerHours, previous: previous?.workerHours } : undefined
        }
      >
        capacity offered by worker limits
      </Tile>
      <Tile
        label="Busy hours"
        value={totals ? formatHours(totals.busyHours) : '—'}
        delta={totals ? { field: 'busyHours', current: totals.busyHours, previous: previous?.busyHours } : undefined}
      >
        {ours && totals && totals.busyHours > 0
          ? `${formatPercent(freeBusy / totals.busyHours)} not on a paid plan`
          : 'workers actually running'}
      </Tile>
      <Tile
        label="Successful sessions"
        value={totals ? formatCount(totals.sessionsSucceeded) : '—'}
        delta={
          totals
            ? { field: 'sessionsSucceeded', current: totals.sessionsSucceeded, previous: previous?.sessionsSucceeded }
            : undefined
        }
      >
        {sessions > 0
          ? `${formatCount(totals?.sessionsFailed ?? 0)} failed (${formatPercent((totals?.sessionsFailed ?? 0) / sessions)})`
          : 'no sessions ended'}
      </Tile>
    </div>
  );
}
