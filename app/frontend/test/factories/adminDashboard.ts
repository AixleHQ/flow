import type {
  AgencyCost,
  CompanyBreakdown,
  DashboardPaths,
  Snapshot,
  Tenant,
  UsageDay,
} from 'shared/components/TenantDashboard/types';

type SegmentCounts = NonNullable<Snapshot['segments']>;

// The admin's own copy of the page.
export const buildDashboardPaths = (overrides: Partial<DashboardPaths> = {}): DashboardPaths => ({
  base: '/admin/dashboard',
  companyRecords: '/admin/companies',
  ...overrides,
});

// A customer paying through Stripe that came to us directly, as Usage::TenantReport lists it.
export const buildTenant = (overrides: Partial<Tenant> = {}): Tenant => ({
  id: 1,
  name: 'Acme',
  createdAt: '2026-03-09T22:15:00Z',
  accountStatus: 'active_customer',
  accountType: 'paid',
  accountSegment: 'customer',
  billingMethod: 'saas_stripe',
  channel: null,
  ...overrides,
});

// The active companies of each segment, and the agency clients among them, as
// the platform's copy of Usage::TenantReport counts them; none unless given.
export const buildSegmentCounts = (overrides: Partial<SegmentCounts> = {}): SegmentCounts => ({
  customer: { companies: 0, agencyClients: 0 },
  internal: { companies: 0, agencyClients: 0 },
  partner: { companies: 0, agencyClients: 0 },
  ...overrides,
});

// A client as an agency's own copy of the report lists it: no account type, billing method or channel.
export const buildAgencyTenant = (overrides: Partial<Tenant> = {}): Tenant => ({
  id: 1,
  name: 'Acme',
  createdAt: '2026-03-09T22:15:00Z',
  accountStatus: 'active_customer',
  accountType: null,
  billingMethod: null,
  ...overrides,
});

// One tenant's whole UTC day at a steady two workers out of a limit of four, as
// Usage::TenantReport sends it.
export const buildUsageDay = (overrides: Partial<UsageDay> = {}): UsageDay => ({
  companyId: 1,
  day: '2026-10-14',
  hours: 24,
  offeredSeconds: 4 * 24 * 3600,
  occupiedSeconds: 2 * 24 * 3600,
  unlimitedSeconds: 0,
  limitMin: 4,
  limitMax: 4,
  peakWorkers: 3,
  sessionsQueued: 40,
  sessionsAdmitted: 40,
  waitSecondsTotal: 40 * 30,
  waitSecondsMax: 120,
  sessionsSucceeded: 38,
  sessionsFailed: 2,
  billingClass: 'paying',
  ...overrides,
});

// What an agency's own people's sessions in one client cost in models on one UTC
// day, as an agency's copy of Usage::TenantReport sends it.
export const buildAgencyCost = (overrides: Partial<AgencyCost> = {}): AgencyCost => ({
  companyId: 1,
  day: '2026-10-14',
  costCents: 1250,
  ...overrides,
});

// A company with a limit of two whose queue backed up in a few busy stretches, as
// Usage::CompanyBreakdown sends it.
export const buildCompanyBreakdown = (overrides: Partial<CompanyBreakdown> = {}): CompanyBreakdown => ({
  companyId: 1,
  workerLimit: 2,
  projectDefault: 4,
  capacity: { offeredHours: 720, timeAtCapacity: 0.06, waited: 80, waitedAtCapacity: 76 },
  waits: {
    sessions: 400,
    waited: 80,
    average: 95,
    p50: 0,
    p90: 340,
    p95: 600,
    p99: 1_500,
    max: 4_800,
    p95OfWaited: 1_400,
    aheadAverage: 0.3,
    aheadP95: 2,
    aheadMax: 9,
  },
  runs: {
    runs: 300,
    averageSteps: 1.3,
    waited: 70,
    average: 120,
    p50: 0,
    p90: 420,
    p95: 700,
    p99: 2_000,
    max: 6_000,
    p95OfWaited: 1_800,
  },
  projects: [
    {
      id: 7,
      name: 'Support desk',
      limit: 1,
      reserved: true,
      sessions: 300,
      waited: 75,
      p95: 900,
      max: 4_800,
      aheadMax: 9,
    },
    { id: 8, name: 'Docs', limit: 4, reserved: false, sessions: 100, waited: 5, p95: 40, max: 200, aheadMax: 1 },
  ],
  days: [
    { day: '2026-10-13', sessions: 12, waited: 0, p95: 4 },
    { day: '2026-10-14', sessions: 230, waited: 51, p95: 7_260 },
    { day: '2026-10-15', sessions: 170, waited: 29, p95: 840 },
  ],
  timeZone: 'America/New_York',
  hours: Array.from({ length: 24 }, (_, hour) =>
    hour === 10
      ? { hour, sessions: 95, waited: 41, p95: 2_700 }
      : { hour, sessions: hour > 8 && hour < 18 ? 30 : 0, waited: 0, p95: hour > 8 && hour < 18 ? 20 : null },
  ),
  ...overrides,
});
