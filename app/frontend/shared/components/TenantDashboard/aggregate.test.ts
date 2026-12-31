import { describe, expect, it } from 'vitest';

import { buildAgencyCost, buildTenant, buildUsageDay } from 'test/factories/adminDashboard';

import {
  byChannel,
  comparisonCut,
  comparisonRange,
  dayUnderWay,
  deltaOf,
  latestCompareStart,
  mondayOf,
  periodsFor,
  rangeOf,
  summarize,
  totalsOf,
  withP95,
  workersOf,
} from './aggregate';

const tenants = [buildTenant()];

describe('periods', () => {
  it('starts weeks on Monday', () => {
    expect(mondayOf('2026-10-19')).toBe('2026-10-19');
    expect(mondayOf('2026-10-18')).toBe('2026-10-12');
  });

  it('spans a whole calendar month', () => {
    expect(rangeOf('month', '2026-02')).toEqual({ start: '2026-02-01', end: '2026-02-28' });
  });

  it('lists the periods that have data, newest first', () => {
    const days = ['2026-09-30', '2026-10-01', '2026-10-14'].map((day) => buildUsageDay({ day }));

    expect(periodsFor('month', days)).toEqual(['2026-10', '2026-09']);
    expect(periodsFor('week', days)).toEqual(['2026-10-12', '2026-09-28']);
  });
});

describe('comparisonRange', () => {
  it('compares a finished month with the whole month before', () => {
    expect(comparisonRange('month', rangeOf('month', '2026-09'), '2026-09-30')).toEqual({
      start: '2026-08-01',
      end: '2026-08-31',
    });
  });

  it('compares a month in progress with the same number of days of the one before', () => {
    expect(comparisonRange('month', rangeOf('month', '2026-10'), '2026-10-19')).toEqual({
      start: '2026-09-01',
      end: '2026-09-19',
    });
  });

  it('never runs past the end of a shorter previous month', () => {
    expect(comparisonRange('month', rangeOf('month', '2026-03'), '2026-03-30')).toEqual({
      start: '2026-02-01',
      end: '2026-02-28',
    });
  });

  it('compares a week in progress with the same days of the week before', () => {
    expect(comparisonRange('week', rangeOf('week', '2026-10-19'), '2026-10-21')).toEqual({
      start: '2026-10-12',
      end: '2026-10-14',
    });
  });

  it('compares a custom range with the same number of days just before it', () => {
    expect(comparisonRange('custom', { start: '2026-10-10', end: '2026-10-14' }, '2026-10-19')).toEqual({
      start: '2026-10-05',
      end: '2026-10-09',
    });
  });
});

describe('comparisonRange, with a comparison somebody chose', () => {
  it('compares a day with the same weekday of the week before', () => {
    const monday = { start: '2026-10-19', end: '2026-10-19' };

    expect(comparisonRange('day', monday, '2026-10-19')).toEqual({ start: '2026-10-18', end: '2026-10-18' });
    expect(comparisonRange('day', monday, '2026-10-19', 'lastWeek')).toEqual({
      start: '2026-10-12',
      end: '2026-10-12',
    });
  });

  it('runs from the chosen day for as many days as the period has so far', () => {
    const chosen = { start: '2026-08-03' };

    expect(comparisonRange('month', rangeOf('month', '2026-09'), '2026-09-30', chosen)).toEqual({
      start: '2026-08-03',
      end: '2026-09-01',
    });
    expect(comparisonRange('week', rangeOf('week', '2026-10-19'), '2026-10-21', chosen)).toEqual({
      start: '2026-08-03',
      end: '2026-08-05',
    });
  });

  it('can start no later than still ends by the last whole day', () => {
    expect(latestCompareStart(rangeOf('week', '2026-10-19'), '2026-10-21', '2026-10-20')).toBe('2026-10-18');
    expect(latestCompareStart(rangeOf('month', '2026-09'), '2026-09-30', '2026-10-20')).toBe('2026-09-21');
  });
});

describe('a day under way', () => {
  const underWay = { day: '2026-10-21', hours: 18 };
  const week = rangeOf('week', '2026-10-19');

  it('is the one measured only in part', () => {
    expect(dayUnderWay('2026-10-21T18:00:00Z')).toEqual(underWay);
    expect(dayUnderWay('2026-10-22T00:00:00Z')).toBeNull();
    expect(dayUnderWay(null)).toBeNull();
  });

  it('cuts the last day of the comparison at the same hour', () => {
    const before = { start: '2026-10-12', end: '2026-10-14' };

    expect(comparisonCut(week, '2026-10-21', before, underWay)).toEqual({ day: '2026-10-14', hours: 18 });
  });

  it('cuts nothing for a period that ended before it', () => {
    const lastWeek = rangeOf('week', '2026-10-12');
    const before = { start: '2026-10-05', end: '2026-10-11' };

    expect(comparisonCut(lastWeek, '2026-10-18', before, underWay)).toBeNull();
    expect(comparisonCut(week, '2026-10-21', { start: '2026-10-12', end: '2026-10-14' }, null)).toBeNull();
  });

  it('leaves a shorter month before whole', () => {
    const february = { start: '2026-02-01', end: '2026-02-28' };

    expect(
      comparisonCut(rangeOf('month', '2026-03'), '2026-03-30', february, { day: '2026-03-30', hours: 18 }),
    ).toBeNull();
  });
});

describe('summarize', () => {
  it('sums a tenant across its days', () => {
    const days = [
      buildUsageDay({ day: '2026-10-13', limitMin: 2, limitMax: 4, peakWorkers: 4 }),
      buildUsageDay({ day: '2026-10-14', billingClass: 'no_customer' }),
      buildUsageDay({ day: '2026-10-20' }),
    ];

    const [acme] = summarize(days, tenants, { start: '2026-10-01', end: '2026-10-14' });

    expect(acme).toMatchObject({
      name: 'Acme',
      workerHours: 192,
      busyHours: 96,
      utilization: 0.5,
      minWorkers: 2,
      maxWorkers: 4,
      peakWorkers: 4,
      avgWaitSeconds: 30,
      p95WaitSeconds: null,
      sessionsSucceeded: 76,
      sessionsFailed: 4,
      billingClass: 'no_customer',
      createdAt: '2026-03-09T22:15:00Z',
      accountStatus: 'active_customer',
      accountType: 'paid',
      billingMethod: 'saas_stripe',
    });
  });

  it('leaves the account blank for a company the report sent no tenant for', () => {
    const [unknown] = summarize([buildUsageDay({ companyId: 9 })], tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(unknown).toMatchObject({
      name: 'Company #9',
      createdAt: null,
      accountStatus: null,
      accountType: null,
      billingMethod: null,
    });
  });

  it('counts a tenant without a limit as fully used, with no maximum limit', () => {
    const days = [
      buildUsageDay({
        offeredSeconds: 0,
        unlimitedSeconds: 24 * 3600,
        limitMin: null,
        limitMax: null,
        billingClass: 'unlimited',
      }),
    ];

    const [acme] = summarize(days, tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(acme).toMatchObject({ workerHours: 48, busyHours: 48, utilization: 1, maxWorkers: Infinity });
  });

  it('counts the busy share of a day without a limit as worker hours on a day the limit was cleared', () => {
    const days = [buildUsageDay({ offeredSeconds: 4 * 12 * 3600, unlimitedSeconds: 12 * 3600, limitMax: 4 })];

    const [acme] = summarize(days, tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(acme.workerHours).toBe(72);
    expect(acme.utilization).toBeCloseTo(48 / 72);
  });

  it('has no utilization for a tenant without a limit that ran nothing', () => {
    const days = [buildUsageDay({ offeredSeconds: 0, occupiedSeconds: 0, unlimitedSeconds: 24 * 3600 })];

    const [acme] = summarize(days, tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(acme.workerHours).toBe(0);
    expect(acme.utilization).toBeNull();
  });

  it('has no wait for a tenant that admitted nothing', () => {
    const days = [buildUsageDay({ sessionsAdmitted: 0, waitSecondsTotal: 0, waitSecondsMax: 0 })];

    const [acme] = summarize(days, tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(acme.avgWaitSeconds).toBeNull();
  });

  it("sums the model cost of an agency's own sessions in each client over the range, and its total", () => {
    const days = [
      buildUsageDay({ day: '2026-10-13' }),
      buildUsageDay({ day: '2026-10-14' }),
      buildUsageDay({ companyId: 2, day: '2026-10-14' }),
      buildUsageDay({ companyId: 3, day: '2026-10-14' }),
    ];
    const costs = [
      buildAgencyCost({ day: '2026-10-12', costCents: 9_999 }),
      buildAgencyCost({ day: '2026-10-13', costCents: 1_000 }),
      buildAgencyCost({ day: '2026-10-14', costCents: 250 }),
      buildAgencyCost({ companyId: 2, day: '2026-10-14', costCents: 4_000 }),
      buildAgencyCost({ day: '2026-10-15', costCents: 9_999 }),
    ];

    const rows = summarize(days, tenants, { start: '2026-10-13', end: '2026-10-14' }, costs);

    expect(rows.map((row) => [row.tenantId, row.agencyCostCents])).toEqual([
      [1, 1_250],
      [2, 4_000],
      [3, 0],
    ]);
    expect(totalsOf(rows)?.agencyCostCents).toBe(5_250);
  });

  it('has no agency cost in our copy, which sends none', () => {
    const [acme] = summarize([buildUsageDay()], tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(acme.agencyCostCents).toBe(0);
  });

  it("takes each tenant's p95 from the server, and has none for a tenant it did not measure", () => {
    const rows = summarize([buildUsageDay()], tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(withP95(rows, new Map([[1, 600]]))[0].p95WaitSeconds).toBe(600);
    expect(withP95(rows, new Map())[0].p95WaitSeconds).toBeNull();
    expect(withP95(rows, undefined)[0].p95WaitSeconds).toBeNull();
  });
});

describe('the billing split', () => {
  const HOUR = 3600;
  const companies = [
    buildTenant({ id: 1, name: 'Acme' }),
    buildTenant({ id: 2, name: 'Globex', billingMethod: 'saas_aws_marketplace' }),
    buildTenant({ id: 3, name: 'Carried', accountType: 'managed', billingMethod: null }),
  ];
  const range = { start: '2026-10-13', end: '2026-10-14' };

  // Acme ends its trial at noon on the 14th and pays by card; the meter bills it
  // from 12:30, so the half hour before is offered and billed to nobody.
  const days = [
    buildUsageDay({ day: '2026-10-13', billingClass: 'trial', trialSeconds: 96 * HOUR }),
    buildUsageDay({ day: '2026-10-14', trialSeconds: 48 * HOUR, billedStripeSeconds: 46 * HOUR }),
    buildUsageDay({ companyId: 2, day: '2026-10-14', billedAwsSeconds: 96 * HOUR }),
    buildUsageDay({
      companyId: 3,
      day: '2026-10-14',
      billingClass: 'managed',
      offeredSeconds: 0,
      unlimitedSeconds: 24 * HOUR,
      limitMin: null,
      limitMax: null,
      managedSeconds: 48 * HOUR,
    }),
  ];

  it('splits each tenant by the hours of each class, the parts adding up to its worker hours', () => {
    const rows = summarize(days, companies, range, [], 5);
    const byName = new Map(rows.map((row) => [row.name, row]));

    expect(byName.get('Acme')).toMatchObject({
      workerHours: 192,
      billableHours: 46,
      stripeHours: 46,
      awsHours: 0,
      trialHours: 144,
      managedHours: 0,
      notBilledHours: 2,
      expectedRevenue: 230,
      managedCost: 0,
    });
    expect(byName.get('Globex')).toMatchObject({ billableHours: 96, awsHours: 96, expectedRevenue: 480 });
    expect(byName.get('Carried')).toMatchObject({
      workerHours: 48,
      billableHours: 0,
      managedHours: 48,
      notBilledHours: 0,
      expectedRevenue: 0,
      managedCost: 240,
    });
    for (const row of rows) {
      expect(row.billableHours + row.trialHours + row.managedHours + row.notBilledHours).toBeCloseTo(row.workerHours);
    }
  });

  it('totals the split, the revenue and the managed cost over every tenant', () => {
    expect(totalsOf(summarize(days, companies, range, [], 5))).toMatchObject({
      workerHours: 336,
      billableHours: 142,
      stripeHours: 46,
      awsHours: 96,
      trialHours: 144,
      managedHours: 48,
      notBilledHours: 2,
      expectedRevenue: 710,
      managedCost: 240,
    });
  });

  it('gives away no more than the ledger left unbilled', () => {
    const [row] = summarize(
      [buildUsageDay({ billedStripeSeconds: 90 * HOUR, trialSeconds: 10 * HOUR, managedSeconds: 10 * HOUR })],
      tenants,
      { start: '2026-10-14', end: '2026-10-14' },
    );

    expect(row).toMatchObject({
      workerHours: 96,
      billableHours: 90,
      trialHours: 6,
      managedHours: 0,
      notBilledHours: 0,
    });
  });

  it('counts every worker hour as not billed in a report that sends no billing', () => {
    const [row] = summarize([buildUsageDay()], tenants, { start: '2026-10-14', end: '2026-10-14' });

    expect(row).toMatchObject({ billableHours: 0, notBilledHours: 96, expectedRevenue: 0 });
  });
});

describe('byChannel', () => {
  it('sets the companies every agency brought apart from those that came directly', () => {
    const rows = summarize(
      [1, 2, 3, 4].map((companyId) => buildUsageDay({ companyId })),
      [
        buildTenant({ id: 1 }),
        buildTenant({ id: 2, channel: 'Northwind Partners' }),
        buildTenant({ id: 3, channel: 'Contoso Consulting' }),
      ],
      { start: '2026-10-14', end: '2026-10-14' },
    );

    const { direct, agencies } = byChannel(rows);

    expect(direct.map((row) => row.tenantId)).toEqual([1, 4]);
    expect(agencies.map((row) => row.tenantId)).toEqual([2, 3]);
  });
});

describe('workersOf', () => {
  const twoDays = { start: '2026-10-13', end: '2026-10-14' };

  it("averages the workers offered over the period's hours, split by each day's billing class", () => {
    const days = [
      buildUsageDay({ day: '2026-10-13', offeredSeconds: 1 * 24 * 3600, billingClass: 'trial' }),
      buildUsageDay({ day: '2026-10-14', offeredSeconds: 3 * 24 * 3600, billingClass: 'paying' }),
      buildUsageDay({ companyId: 2, day: '2026-10-13', offeredSeconds: 2 * 24 * 3600, billingClass: 'managed' }),
      buildUsageDay({ companyId: 2, day: '2026-10-14', offeredSeconds: 2 * 24 * 3600, billingClass: 'managed' }),
    ];

    expect(workersOf(days, twoDays, new Set([1, 2]))).toEqual({ paying: 1.5, trial: 0.5, managed: 2, unbilled: 0 });
  });

  it('counts a company offered nothing for want of a limit at the most workers it held at once', () => {
    const unlimited = { offeredSeconds: 0, unlimitedSeconds: 24 * 3600, limitMin: null, limitMax: null };
    const days = [
      buildUsageDay({ ...unlimited, day: '2026-10-13', peakWorkers: 5, billingClass: 'managed' }),
      buildUsageDay({ ...unlimited, day: '2026-10-14', peakWorkers: 3, billingClass: 'managed' }),
      buildUsageDay({ ...unlimited, companyId: 2, peakWorkers: 2, billingClass: 'unlimited' }),
    ];

    expect(workersOf(days, twoDays, new Set([1, 2]))).toEqual({ paying: 0, trial: 0, managed: 5, unbilled: 2 });
  });

  it("counts only the companies asked for, over every company's hours", () => {
    const days = [
      buildUsageDay({ day: '2026-10-13' }),
      buildUsageDay({ companyId: 2, day: '2026-10-14', billingClass: 'trial' }),
    ];

    expect(workersOf(days, twoDays, new Set([1]))).toEqual({ paying: 2, trial: 0, managed: 0, unbilled: 0 });
  });

  it('averages a day still under way over the hours measured so far', () => {
    const days = [buildUsageDay({ hours: 6, offeredSeconds: 4 * 6 * 3600 })];

    expect(workersOf(days, twoDays, new Set([1]))?.paying).toBe(4);
  });

  it('has nothing to say about a period with no measured hours', () => {
    expect(workersOf([buildUsageDay({ day: '2026-10-20' })], twoDays, new Set([1]))).toBeNull();
  });
});

describe('deltaOf', () => {
  it('reports utilization in points and marks a rise as better', () => {
    expect(deltaOf('utilization', 0.62, 0.5)).toEqual({ text: '▲ +12 pts', tone: 'good' });
  });

  it('marks a longer wait and more failures as worse', () => {
    expect(deltaOf('avgWaitSeconds', 90, 60)).toEqual({ text: '▲ +50%', tone: 'bad' });
    expect(deltaOf('sessionsFailed', 1, 4)).toEqual({ text: '▼ −75%', tone: 'good' });
  });

  it('gives hours no better direction', () => {
    expect(deltaOf('workerHours', 50, 100)).toEqual({ text: '▼ −50%', tone: 'neutral' });
  });

  it('marks more billed hours and revenue as better, and more hours billed to nobody as worse', () => {
    expect(deltaOf('billableHours', 120, 100)).toEqual({ text: '▲ +20%', tone: 'good' });
    expect(deltaOf('expectedRevenue', 400, 500)).toEqual({ text: '▼ −20%', tone: 'bad' });
    expect(deltaOf('notBilledHours', 3, 2)).toEqual({ text: '▲ +50%', tone: 'bad' });
    expect(deltaOf('trialHours', 3, 2)).toEqual({ text: '▲ +50%', tone: 'neutral' });
  });

  it('counts workers rather than taking a percentage', () => {
    expect(deltaOf('peakWorkers', 5, 3)).toEqual({ text: '▲ +2', tone: 'neutral' });
    expect(deltaOf('maxWorkers', 3, 3)).toEqual({ text: 'no change', tone: 'neutral' });
  });

  it('counts average workers to a tenth', () => {
    expect(deltaOf('averageWorkers', 12.34, 10)).toEqual({ text: '▲ +2.3', tone: 'neutral' });
    expect(deltaOf('averageWorkers', 10.02, 10)).toEqual({ text: 'no change', tone: 'neutral' });
  });

  it('calls growth from nothing new, and has nothing to say without a figure on both sides', () => {
    expect(deltaOf('sessionsSucceeded', 4, 0)).toEqual({ text: 'new', tone: 'neutral' });
    expect(deltaOf('utilization', null, 0.5)).toBeNull();
    expect(deltaOf('maxWorkers', Infinity, 4)).toBeNull();
  });
});
