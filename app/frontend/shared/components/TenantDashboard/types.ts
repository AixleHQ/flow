// What Usage::TenantReport renders into the admin dashboard (keys camelized by
// Admin::DashboardsController): one row per company per UTC day, and the
// platform's size as it stands. An agency's copy (Web::Agency::DashboardsController)
// carries its clients only, for the days they were its clients.

export type BillingClass =
  'not_metered' | 'inactive' | 'managed' | 'blocked' | 'trial' | 'unlimited' | 'no_customer' | 'paying';

export interface UsageDay {
  companyId: number;
  day: string;
  hours: number;
  offeredSeconds: number;
  occupiedSeconds: number;
  unlimitedSeconds: number;
  limitMin: number | null;
  limitMax: number | null;
  peakWorkers: number;
  sessionsQueued: number;
  sessionsAdmitted: number;
  waitSecondsTotal: number;
  waitSecondsMax: number;
  sessionsSucceeded: number;
  sessionsFailed: number;
  billingClass: BillingClass;
  /**
   * Our copy where we host only. What the meter sent each provider, from its
   * ledger, and the worker-seconds of the day's trial and managed hours.
   */
  billedStripeSeconds?: number;
  billedAwsSeconds?: number;
  trialSeconds?: number;
  managedSeconds?: number;
}

// Billing::AccountClassification: how each company stands now, whatever period is shown.
export type AccountStatus =
  | 'active_customer'
  | 'trial_active'
  | 'trial_expired'
  | 'canceled'
  | 'locked_nonpayment'
  | 'pending_activation'
  | 'active_internal'
  | 'active_partner'
  | 'pending_deletion'
  | 'inactive';

export type AccountType = 'paid' | 'managed';

/** Company::ACCOUNT_SEGMENTS: who the account is to us, set by hand in the admin. */
export type AccountSegment = 'customer' | 'internal' | 'partner';

export type BillingMethod = 'saas_stripe' | 'saas_aws_marketplace' | 'self_hosted_aws_marketplace';

export interface Tenant {
  id: number;
  name: string;
  /** When the company was created, as an ISO 8601 UTC instant. */
  createdAt: string;
  accountStatus: AccountStatus;
  /** Null in an agency's copy: whether we carry a company is ours alone. */
  accountType: AccountType | null;
  /** Null when nobody invoices the company (managed, not paying yet, self-hosted), and in an agency's copy. */
  billingMethod: BillingMethod | null;
  /** The agency the company is attached to now, by name; null when it came to us directly. Our copy only. */
  channel?: string | null;
  /** Null in an agency's copy: who the account is to us is ours alone. */
  accountSegment?: AccountSegment | null;
}

export interface Snapshot {
  companies: number;
  members: number;
  projects: number;
  /** The platform's report only: how many of the active companies are an agency's clients now. */
  agencyClients?: number;
  /** The platform's report only: the active companies of each segment, and the agency clients among them. */
  segments?: Record<AccountSegment, { companies: number; agencyClients: number }>;
}

/** The model cost of the sessions an agency's own people ran in one client on one UTC day of the attachment. */
export interface AgencyCost {
  companyId: number;
  day: string;
  costCents: number;
}

export interface DashboardData {
  tenants: Tenant[];
  days: UsageDay[];
  measuredThrough: string | null;
  snapshot: Snapshot;
  /** An agency's copy only. */
  agencyCosts?: AgencyCost[];
  /** Our copy where we host only: the list price, in US dollars, that billable and managed hours are priced at. */
  pricing?: { workerHourRate: number };
}

// What Admin::DashboardCompaniesController returns for one company over the
// dashboard's selected days (Usage::CompanyBreakdown). Waits are in seconds.

export interface WaitStats {
  waited: number;
  average: number | null;
  p50: number | null;
  p90: number | null;
  p95: number | null;
  p99: number | null;
  max: number | null;
  p95OfWaited: number | null;
}

export interface SessionWaits extends WaitStats {
  sessions: number;
  aheadAverage: number | null;
  aheadP95: number | null;
  aheadMax: number | null;
}

export interface RunWaits extends WaitStats {
  runs: number;
  averageSteps: number | null;
}

export interface Capacity {
  /** Hours in which the company had workers; zero when it had no limit. */
  offeredHours: number;
  /** Share of those hours with every worker busy at once. */
  timeAtCapacity: number | null;
  waited: number;
  waitedAtCapacity: number;
}

export interface ProjectQueue {
  id: number;
  name: string;
  /** Null for a project with no limit (self-hosted, no default configured). */
  limit: number | null;
  reserved: boolean;
  sessions: number;
  waited: number;
  p95: number | null;
  max: number | null;
  aheadMax: number;
}

export interface WaitDay {
  day: string;
  sessions: number;
  waited: number;
  p95: number | null;
}

/** One hour of the viewer's day, over every day of the period, by the hour a session joined the queue. */
export interface WaitHour {
  hour: number;
  sessions: number;
  waited: number;
  p95: number | null;
}

export interface CompanyBreakdown {
  companyId: number;
  workerLimit: number | null;
  /** Null where a project without a limit of its own has none. */
  projectDefault: number | null;
  capacity: Capacity;
  waits: SessionWaits;
  runs: RunWaits;
  projects: ProjectQueue[];
  days: WaitDay[];
  /** The zone the hours are in: the one asked for, or UTC when the server does not know it. */
  timeZone: string;
  hours: WaitHour[];
}

/** One company's p95 wait over a range, from Admin::DashboardCompaniesController#waits. */
export interface TenantWait {
  companyId: number;
  p95: number;
}

/**
 * Whose copy of the page it is: ours (the admin's and /dashboard) or an agency's,
 * which leaves out what is ours alone — whether we carry a company, who invoices
 * it, its billing class and the channel it came through.
 */
export type DashboardVariant = 'platform' | 'agency';

/** Where the page's JSON lives, which depends on the copy it is shown in: the admin's, /dashboard or an agency's. */
export interface DashboardPaths {
  /** `/admin/dashboard`, `/dashboard` or `/agency/<slug>/dashboard`; the JSON hangs off it. */
  base: string;
  /** `/admin/companies`, in the admin only: a company there links to its record. */
  companyRecords?: string;
}
