import '@testing-library/jest-dom/vitest';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import {
  buildAgencyCost,
  buildAgencyTenant,
  buildCompanyBreakdown,
  buildDashboardPaths,
  buildSegmentCounts,
  buildTenant,
  buildUsageDay,
} from 'test/factories/adminDashboard';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { fireEvent, render, screen, userEvent, waitFor, within } from 'test/renderPage';

import Dashboard from './Dashboard';
import type { DashboardData } from './types';

const now = new Date('2026-10-16T12:00:00Z');
const paths = buildDashboardPaths();

const data: DashboardData = {
  tenants: [
    buildTenant({ id: 1, name: 'Acme', createdAt: '2026-03-09T22:15:00Z' }),
    buildTenant({
      id: 2,
      name: 'Globex',
      createdAt: '2026-10-02T08:00:00Z',
      accountType: 'managed',
      billingMethod: null,
    }),
  ],
  days: [
    buildUsageDay({ companyId: 1, day: '2026-09-15', sessionsSucceeded: 10 }),
    buildUsageDay({ companyId: 1, day: '2026-10-14', sessionsSucceeded: 20 }),
    buildUsageDay({
      companyId: 2,
      day: '2026-10-15',
      offeredSeconds: 0,
      unlimitedSeconds: 24 * 3600,
      limitMin: null,
      limitMax: null,
      billingClass: 'managed',
    }),
  ],
  measuredThrough: '2026-10-16T11:00:00Z',
  snapshot: {
    companies: 2,
    members: 14,
    projects: 5,
    segments: buildSegmentCounts({ customer: { companies: 2, agencyClients: 0 } }),
  },
};

const rowOf = (name: string) => screen.getByRole('row', { name: new RegExp(`^${name}`) });
const tile = (name: string) => within(screen.getByRole('region', { name }));
const sortBy = (name: string) => within(screen.getByRole('columnheader', { name })).getByRole('button');
const filter = (name: string) =>
  within(screen.getByRole('group', { name: 'Filters' })).getByRole('button', { name: new RegExp(`^${name}`) });
const compareWith = () => screen.getByRole('combobox', { name: 'Compare with' });
const showMonth = () => userEvent.click(screen.getByRole('button', { name: 'Month' }));

describe('Dashboard', () => {
  beforeEach(() => {
    answerFetch({ 'GET /admin/dashboard/waits.json': [] });
    // The page reads its view from the URL and writes it back, and jsdom keeps the URL between tests.
    window.history.replaceState(null, '', '/admin/dashboard');
  });

  it('opens on the current week, one row per company, with when each was created and its status, type and billing method', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByRole('button', { name: 'Week' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('combobox', { name: 'Period' })).toHaveDisplayValue('Week of Oct 12, 2026 (current)');
    expect(screen.getByText('Oct 14 – Oct 15, 2026 · to date · 2 of 2 companies')).toBeInTheDocument();
    const [, , , acmeCreated, acmeStatus, acmeType, acmeMethod] = within(rowOf('Acme')).getAllByRole('cell');
    expect(acmeCreated).toHaveTextContent('Mar 9, 2026');
    expect(acmeStatus).toHaveTextContent('Active Customer');
    expect(acmeType).toHaveTextContent('Paid Account');
    expect(acmeMethod).toHaveTextContent('SaaS – Stripe');
    const [, , , , , globexType, globexMethod] = within(rowOf('Globex')).getAllByRole('cell');
    expect(globexType).toHaveTextContent('Managed by Aixle');
    expect(globexMethod).toHaveTextContent('—');
    expect(screen.getByRole('button', { name: 'Acme' })).toBeInTheDocument();
  });

  it('leads with utilization and the waits, keeping the other columns in their order', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getAllByRole('columnheader').map((header) => header.textContent)).toEqual([
      'Company',
      'Utilization',
      'Average wait',
      'p95 wait',
      'Account created',
      'Account status',
      'Account type',
      'Billing method',
      'Channel',
      'Worker hours',
      'Busy hours',
      'Min workers',
      'Max workers',
      'Peak workers',
      'Successful sessions',
      'Failed sessions',
    ]);
  });

  it('puts every company and total cell under its own header', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    const headers = screen.getAllByRole('columnheader').map((header) => header.textContent ?? '');
    const under = (row: string, header: string) => within(rowOf(row)).getAllByRole('cell')[headers.indexOf(header) - 1];

    expect(under('Acme', 'Utilization')).toHaveTextContent(/^50%/);
    expect(under('Acme', 'Account created')).toHaveTextContent('Mar 9, 2026');
    expect(under('Acme', 'Successful sessions')).toHaveTextContent(/^20/);
    expect(under('Total, companies shown', 'Utilization')).toBeEmptyDOMElement();
    expect(under('Total, companies shown', 'Worker hours')).toHaveTextContent(/^144/);
    expect(under('Total, companies shown', 'Busy hours')).toHaveTextContent(/^96/);
    expect(under('Total, companies shown', 'Peak workers')).toBeEmptyDOMElement();
    expect(under('Total, companies shown', 'Successful sessions')).toHaveTextContent(/^58/);
    expect(under('Total, companies shown', 'Failed sessions')).toHaveTextContent(/^4/);
  });

  it('sorts by account status', async () => {
    const locked = {
      ...data,
      tenants: [data.tenants[0], buildTenant({ id: 2, name: 'Globex', accountStatus: 'locked_nonpayment' })],
    };
    render(<Dashboard paths={paths} data={locked} now={now} />);
    const companiesInOrder = () => screen.getAllByRole('rowheader').map((cell) => cell.textContent);

    await userEvent.click(sortBy('Account status'));
    await userEvent.click(sortBy('Account status'));

    expect(companiesInOrder()).toEqual(['Globex', 'Acme', 'Total, companies shown']);
    expect(within(rowOf('Globex')).getByText('Account Locked – nonpayment')).toBeInTheDocument();
  });

  it('shows the platform as it stands in tiles', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(tile('Companies').getByText('2')).toBeInTheDocument();
    expect(tile('Companies').getByText('1 paying · 1 managed')).toBeInTheDocument();
    expect(tile('People').getByText('14')).toBeInTheDocument();
    expect(tile('Projects').getByText('5')).toBeInTheDocument();
  });

  it('counts companies by the same account columns as the table, whichever provider bills them', () => {
    const accounts = {
      ...data,
      tenants: [
        ...data.tenants,
        buildTenant({ id: 3, name: 'Initech', billingMethod: 'saas_aws_marketplace' }),
        buildTenant({ id: 4, name: 'Hooli', accountStatus: 'trial_active', billingMethod: null }),
        buildTenant({ id: 5, name: 'Umbrella', accountStatus: 'canceled', billingMethod: 'saas_aws_marketplace' }),
      ],
      days: [...data.days, buildUsageDay({ companyId: 3, day: '2026-10-15' })],
      snapshot: {
        ...data.snapshot,
        companies: 5,
        segments: buildSegmentCounts({ customer: { companies: 5, agencyClients: 0 } }),
      },
    };
    render(<Dashboard paths={paths} data={accounts} now={now} />);

    expect(tile('Companies').getByText('5')).toBeInTheDocument();
    expect(tile('Companies').getByText('2 paying · 1 trial · 1 canceled · 1 managed')).toBeInTheDocument();
  });

  it('shows customers only until the segment filter is cleared, counting ours and partners apart', async () => {
    const segmented = {
      ...data,
      tenants: [
        ...data.tenants,
        buildTenant({ id: 3, name: 'Initech', accountStatus: 'active_internal', accountSegment: 'internal' }),
        buildTenant({ id: 4, name: 'Hooli', accountStatus: 'active_partner', accountSegment: 'partner' }),
      ],
      days: [
        ...data.days,
        buildUsageDay({ companyId: 3, day: '2026-10-15', sessionsSucceeded: 5 }),
        buildUsageDay({ companyId: 4, day: '2026-10-15', sessionsSucceeded: 7 }),
      ],
      snapshot: {
        ...data.snapshot,
        companies: 6,
        segments: buildSegmentCounts({
          customer: { companies: 3, agencyClients: 0 },
          internal: { companies: 2, agencyClients: 0 },
          partner: { companies: 1, agencyClients: 0 },
        }),
      },
    };
    render(<Dashboard paths={paths} data={segmented} now={now} />);

    expect(filter('Segment')).toHaveAccessibleName('Segment: Customer');
    expect(screen.queryByRole('rowheader', { name: 'Initech' })).not.toBeInTheDocument();
    expect(screen.queryByRole('rowheader', { name: 'Hooli' })).not.toBeInTheDocument();
    expect(tile('Companies').getByText('3')).toBeInTheDocument();
    expect(tile('Companies').getByText('1 paying · 1 managed')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('58')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Clear filters' }));

    expect(filter('Segment')).toHaveAccessibleName('Segment');
    expect(within(rowOf('Initech')).getByText('Active Internal')).toBeInTheDocument();
    expect(within(rowOf('Hooli')).getByText('Active Partner')).toBeInTheDocument();
    expect(tile('Companies').getByText('6')).toBeInTheDocument();
    expect(tile('Companies').getByText('1 paying · 1 managed · 1 internal · 1 partner')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('70')).toBeInTheDocument();
    await waitFor(() => expect(window.location.search).toBe('?segment=all'));
  });

  it('opens on every segment, or on those its URL names', () => {
    const segmented = {
      ...data,
      tenants: [...data.tenants, buildTenant({ id: 3, name: 'Initech', accountSegment: 'internal' })],
      days: [...data.days, buildUsageDay({ companyId: 3, day: '2026-10-15' })],
    };
    window.history.replaceState(null, '', '/admin/dashboard?segment=internal');
    const { unmount } = render(<Dashboard paths={paths} data={segmented} now={now} />);

    expect(filter('Segment')).toHaveAccessibleName('Segment: Internal');
    expect(screen.getByRole('rowheader', { name: 'Initech' })).toBeInTheDocument();
    expect(screen.queryByRole('rowheader', { name: 'Acme' })).not.toBeInTheDocument();
    unmount();

    window.history.replaceState(null, '', '/admin/dashboard?segment=all');
    render(<Dashboard paths={paths} data={segmented} now={now} />);

    expect(screen.getByRole('rowheader', { name: 'Initech' })).toBeInTheDocument();
    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
  });

  it('shows what the period used in tiles, and how much of it nobody pays for', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await showMonth();

    expect(tile('Busy hours').getByText('96')).toBeInTheDocument();
    expect(tile('Busy hours').getByText('50% not on a paid plan')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('58')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('▲ +480%')).toBeInTheDocument();
  });

  it('flags a company that runs free without being managed', () => {
    const unbilled = {
      ...data,
      days: [...data.days, buildUsageDay({ companyId: 1, day: '2026-10-16', billingClass: 'unlimited' as const })],
    };
    render(<Dashboard paths={paths} data={unbilled} now={now} />);

    expect(tile('Companies').getByText(/1 not billed/)).toBeInTheDocument();
    expect(tile('Average workers').getByText(/1\.3 not billed/)).toBeInTheDocument();
  });

  it('averages the workers offered in the period by billing class, for the companies the filters keep', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await showMonth();

    expect(tile('Average workers').getByText('5')).toBeInTheDocument();
    expect(tile('Average workers').getByText('▲ +1')).toBeInTheDocument();
    expect(tile('Average workers').getByText('2 paying · 3 managed')).toBeInTheDocument();

    await userEvent.click(filter('Account type'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Paid Account' }));

    expect(tile('Average workers').getByText('2')).toBeInTheDocument();
    expect(tile('Average workers').getByText('▼ −2')).toBeInTheDocument();
    expect(tile('Average workers').getByText('2 paying')).toBeInTheDocument();
  });

  it("shows each company's p95 wait for the period, and its change from the period before", async () => {
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementation(async (input) =>
        jsonResponse(
          String(input).includes('from=2026-10-01') ? [{ companyId: 1, p95: 600 }] : [{ companyId: 1, p95: 400 }],
        ),
      );
    render(<Dashboard paths={paths} data={data} now={now} />);
    await showMonth();

    expect(await within(rowOf('Acme')).findByText('10 min')).toBeInTheDocument();
    expect(await within(rowOf('Acme')).findByText('▲ +50%')).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith(
      '/admin/dashboard/waits.json?from=2026-10-01&to=2026-10-31',
      expect.objectContaining({ headers: { Accept: 'application/json' } }),
    );
  });

  it('reads the p95 wait from the copy of the page it is shown in', async () => {
    const fetchSpy = answerFetch({ 'GET /dashboard/waits.json': [{ companyId: 1, p95: 600 }] });
    render(<Dashboard paths={{ base: '/dashboard' }} data={data} now={now} />);

    expect(await within(rowOf('Acme')).findByText('10 min')).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith(
      '/dashboard/waits.json?from=2026-10-12&to=2026-10-18',
      expect.objectContaining({ headers: { Accept: 'application/json' } }),
    );
  });

  it('says so when the p95 wait cannot be loaded', async () => {
    answerFetch({ 'GET /admin/dashboard/waits.json': jsonResponse({}, 500) });
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(await screen.findByRole('alert')).toHaveTextContent('p95 wait could not be loaded');
  });

  it('shows a company without a limit as unlimited and fully used', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    const globex = within(rowOf('Globex'));
    expect(globex.getAllByText('∞')).toHaveLength(2);
    const [utilization, , , , , , , , workerHours, busyHours] = globex.getAllByRole('cell');
    expect(workerHours).toHaveTextContent(/^48/);
    expect(busyHours).toHaveTextContent(/^48/);
    expect(utilization).toHaveTextContent(/^100%/);
  });

  it('says so when nothing was measured on the days compared with', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByText('No data to compare with (Oct 5 – Oct 8, 2026)')).toBeInTheDocument();
  });

  it('compares with the same days of the month before', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await showMonth();

    expect(screen.getByText('Change vs Sep 1 – Sep 15, 2026')).toBeInTheDocument();
    expect(within(rowOf('Acme')).getByText('▲ +100%')).toBeInTheDocument();
  });

  it('compares a day with the same weekday of the week before, and keeps the choice in the URL', async () => {
    const days = [
      buildUsageDay({ day: '2026-10-05', sessionsSucceeded: 10 }),
      buildUsageDay({ day: '2026-10-11', sessionsSucceeded: 1 }),
      buildUsageDay({ day: '2026-10-12', sessionsSucceeded: 12 }),
    ];
    render(<Dashboard paths={paths} data={{ ...data, days }} now={now} />);
    await userEvent.click(screen.getByRole('button', { name: 'Day' }));

    expect(screen.getByText('Change vs Sun, Oct 11, 2026')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('▲ +1100%')).toBeInTheDocument();

    await userEvent.selectOptions(compareWith(), 'Same weekday, previous week');

    expect(screen.getByText('Change vs Mon, Oct 5, 2026')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('▲ +20%')).toBeInTheDocument();
    await waitFor(() => expect(window.location.search).toBe('?grain=day&compare=last_week'));

    await userEvent.click(screen.getByRole('button', { name: 'Week' }));

    expect(compareWith()).toHaveDisplayValue('Previous week');
    expect(within(compareWith()).queryByRole('option', { name: /weekday/ })).not.toBeInTheDocument();
  });

  it('compares with as many days from the day somebody chose', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.selectOptions(compareWith(), 'Custom');

    expect(screen.getByLabelText('Starting')).toHaveValue('2026-10-05');

    fireEvent.change(screen.getByLabelText('Starting'), { target: { value: '2026-09-14' } });

    expect(screen.getByText('Change vs Sep 14 – Sep 17, 2026')).toBeInTheDocument();
    expect(within(rowOf('Acme')).getByText('▲ +100%')).toBeInTheDocument();
    await waitFor(() => expect(window.location.search).toBe('?compare=2026-09-14'));

    await showMonth();

    expect(compareWith()).toHaveDisplayValue('Previous month');
  });

  it('never compares with a day still under way, whatever its URL names', () => {
    window.history.replaceState(null, '', '/admin/dashboard?grain=day&period=2026-10-14&compare=2026-10-16');

    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByText('Change vs Thu, Oct 15, 2026')).toBeInTheDocument();
    expect(screen.getByLabelText('On')).toHaveValue('2026-10-15');
  });

  it('steps back to the previous month', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await showMonth();

    await userEvent.click(screen.getByRole('button', { name: 'Previous period' }));

    expect(screen.getByRole('combobox', { name: 'Period' })).toHaveDisplayValue('September 2026');
    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
    expect(screen.queryByRole('rowheader', { name: 'Globex' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Previous period' })).toBeDisabled();
  });

  it('switches to a single day', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(screen.getByRole('button', { name: 'Day' }));

    expect(screen.getByRole('button', { name: 'Day' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('combobox', { name: 'Period' })).toHaveDisplayValue('Thu, Oct 15, 2026');
    expect(screen.getByRole('rowheader', { name: 'Globex' })).toBeInTheDocument();
  });

  it('sums a custom range', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(screen.getByRole('button', { name: 'Custom' }));

    expect(screen.getByLabelText('From')).toHaveValue('2026-10-01');
    expect(screen.getByLabelText('To')).toHaveValue('2026-10-16');
    expect(screen.getByText('Oct 1 – Oct 16, 2026 · custom range · 2 of 2 companies')).toBeInTheDocument();
  });

  it('filters companies by name, and the tiles with them', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.type(screen.getByRole('searchbox', { name: 'Search companies' }), 'glo');

    expect(screen.queryByRole('rowheader', { name: 'Acme' })).not.toBeInTheDocument();
    expect(screen.getByRole('rowheader', { name: 'Globex' })).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('38')).toBeInTheDocument();
  });

  it('sorts by when the account was created, newest first', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    const companiesInOrder = () => screen.getAllByRole('rowheader').map((cell) => cell.textContent);

    await userEvent.click(sortBy('Account created'));
    expect(companiesInOrder()).toEqual(['Globex', 'Acme', 'Total, companies shown']);

    await userEvent.click(sortBy('Account created'));
    expect(companiesInOrder()).toEqual(['Acme', 'Globex', 'Total, companies shown']);
  });

  it('keeps every filter folded until it is opened, one at a time, and folds it on Escape', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();

    await userEvent.click(filter('Account status'));
    expect(filter('Account status')).toHaveAttribute('aria-expanded', 'true');
    expect(screen.getAllByRole('checkbox')).toHaveLength(10);

    await userEvent.click(filter('Billing method'));
    expect(filter('Account status')).toHaveAttribute('aria-expanded', 'false');
    expect(screen.getByRole('checkbox', { name: 'No billing method' })).toBeInTheDocument();

    await userEvent.keyboard('{Escape}');
    expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
    expect(filter('Billing method')).toHaveFocus();
  });

  it('names how many values a filter has once it has more than one', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(filter('Account status'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Trial – Active' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Trial – Expired' }));

    expect(filter('Account status')).toHaveAccessibleName('Account status: 2 selected');
  });

  it('filters by account fields, narrowing the tiles and the total to the companies shown', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(filter('Account type'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Managed by Aixle' }));

    expect(filter('Account type')).toHaveAccessibleName('Account type: Managed by Aixle');
    expect(screen.queryByRole('rowheader', { name: 'Acme' })).not.toBeInTheDocument();
    expect(screen.getByText('Oct 14 – Oct 15, 2026 · to date · 1 of 2 companies')).toBeInTheDocument();
    expect(tile('Companies').getByText('1')).toBeInTheDocument();
    expect(tile('Companies').getByText('1 managed')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('38')).toBeInTheDocument();
    expect(tile('Busy hours').getByText('100% not on a paid plan')).toBeInTheDocument();
    expect(tile('People').getByText('active members, all companies')).toBeInTheDocument();
    expect(within(rowOf('Total, companies shown')).getAllByText('38')).not.toHaveLength(0);
  });

  it('compares the filtered tiles with the same companies in the period before', async () => {
    const both = {
      ...data,
      days: [
        ...data.days,
        buildUsageDay({ companyId: 2, day: '2026-09-10', sessionsSucceeded: 19, billingClass: 'managed' as const }),
      ],
    };
    render(<Dashboard paths={paths} data={both} now={now} />);
    await showMonth();

    await userEvent.click(filter('Account type'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Managed by Aixle' }));

    expect(tile('Successful sessions').getByText('38')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('▲ +100%')).toBeInTheDocument();
  });

  it('filters by the day the account was created', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(filter('Account created'));
    await userEvent.type(screen.getByLabelText('Created from'), '2026-10-01');

    expect(filter('Account created')).toHaveAccessibleName('Account created: from Oct 1, 2026');
    expect(screen.queryByRole('rowheader', { name: 'Acme' })).not.toBeInTheDocument();
    expect(screen.getByRole('rowheader', { name: 'Globex' })).toBeInTheDocument();
  });

  it('clears the filters, keeping the search', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.type(screen.getByRole('searchbox', { name: 'Search companies' }), 'a');
    await userEvent.click(filter('Account status'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Trial – Active' }));
    expect(screen.getByText('No companies match the search and filters.')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Clear filters' }));

    expect(filter('Account status')).toHaveAccessibleName('Account status');
    expect(screen.queryByRole('button', { name: 'Clear filters' })).not.toBeInTheDocument();
    expect(screen.getByRole('searchbox', { name: 'Search companies' })).toHaveValue('a');
    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
  });

  it('opens on the period, the filters and the sort its URL names', () => {
    window.history.replaceState(
      null,
      '',
      '/admin/dashboard?grain=month&period=2026-09&q=ac&status=active_customer&created_from=2026-03-01&sort=createdAt.desc',
    );

    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByRole('button', { name: 'Month' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('combobox', { name: 'Period' })).toHaveDisplayValue('September 2026');
    expect(screen.getByRole('searchbox', { name: 'Search companies' })).toHaveValue('ac');
    expect(filter('Account status')).toHaveAccessibleName('Account status: Active Customer');
    expect(filter('Account created')).toHaveAccessibleName('Account created: from Mar 1, 2026');
    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
    expect(screen.getByRole('columnheader', { name: /^Account created/ })).toHaveAttribute('aria-sort', 'descending');
  });

  it('opens on the custom range its URL names', () => {
    window.history.replaceState(null, '', '/admin/dashboard?grain=custom&start=2026-10-14&end=2026-10-15');

    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByLabelText('From')).toHaveValue('2026-10-14');
    expect(screen.getByLabelText('To')).toHaveValue('2026-10-15');
  });

  it('keeps the period, the filters and the sort in the URL, so a reload shows the same view', async () => {
    const turboState = { turbo: { restorationIdentifier: 'visit-1' } };
    window.history.replaceState(turboState, '', '/admin/dashboard');
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(screen.getByRole('button', { name: 'Custom' }));
    await userEvent.type(screen.getByRole('searchbox', { name: 'Search companies' }), 'glo');
    await userEvent.click(filter('Account type'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Managed by Aixle' }));
    await userEvent.click(sortBy('Account created'));

    await waitFor(() =>
      expect(window.location.search).toBe(
        '?grain=custom&start=2026-10-01&end=2026-10-16&q=glo&type=managed&sort=createdAt.desc',
      ),
    );
    expect(window.location.pathname).toBe('/admin/dashboard');
    expect(window.history.state).toEqual(turboState);

    await userEvent.click(screen.getByRole('button', { name: 'Week' }));
    await userEvent.click(screen.getByRole('button', { name: 'Clear filters' }));

    await waitFor(() => expect(window.location.search).toBe('?q=glo&segment=all&sort=createdAt.desc'));
  });

  it('sorts by a column, and reverses on a second click', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    const companiesInOrder = () => screen.getAllByRole('rowheader').map((cell) => cell.textContent);

    await userEvent.click(screen.getByRole('button', { name: 'Successful sessions' }));
    expect(companiesInOrder()).toEqual(['Globex', 'Acme', 'Total, companies shown']);

    await userEvent.click(screen.getByRole('button', { name: 'Successful sessions' }));
    expect(companiesInOrder()).toEqual(['Acme', 'Globex', 'Total, companies shown']);
    expect(screen.getByRole('columnheader', { name: /Successful sessions/ })).toHaveAttribute('aria-sort', 'ascending');
  });

  it('totals the period across companies', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(within(rowOf('Total, companies shown')).getByText('58')).toBeInTheDocument();
  });

  it('explains the dashboard in headed sections under the table, and says how fresh the data is', () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.getByText('How to read this dashboard')).toBeInTheDocument();
    for (const section of ['Metrics', 'Company attributes', 'Filters and totals', 'Periods and comparison']) {
      expect(screen.getByText(section)).toBeInTheDocument();
    }
    expect(screen.getByText('The limit (∞ when none was set).')).toBeInTheDocument();
    expect(screen.getByText(/sessions started within the p95 wait/)).toBeInTheDocument();
    expect(screen.getByText('People and Projects always count the whole platform.')).toBeInTheDocument();
    expect(screen.getByText(/^“Not billed” in the Companies and Average workers tiles/)).toBeInTheDocument();
    expect(screen.getByText('Weeks run Monday to Sunday.')).toBeInTheDocument();
    expect(screen.getByText(/^Measured through Oct 16, 2026.*11:00 UTC\. Open a company/)).toBeInTheDocument();
  });

  it('shows the channel each company came through: Direct, or the agency it is a client of', () => {
    const channelled = { ...data, tenants: [data.tenants[0], { ...data.tenants[1], channel: 'Northwind Partners' }] };
    render(<Dashboard paths={paths} data={channelled} now={now} />);
    const headers = screen.getAllByRole('columnheader').map((header) => header.textContent ?? '');
    const channelOf = (row: string) => within(rowOf(row)).getAllByRole('cell')[headers.indexOf('Channel') - 1];

    expect(channelOf('Acme')).toHaveTextContent('Direct');
    expect(channelOf('Globex')).toHaveTextContent('Northwind Partners');
  });

  it('filters by channel, keeping the choice in the URL', async () => {
    const channelled = { ...data, tenants: [data.tenants[0], { ...data.tenants[1], channel: 'Northwind Partners' }] };
    render(<Dashboard paths={paths} data={channelled} now={now} />);

    await userEvent.click(filter('Channel'));
    expect(screen.getAllByRole('checkbox')).toHaveLength(2);
    expect(screen.getByRole('checkbox', { name: 'Direct' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('checkbox', { name: 'Northwind Partners' }));

    expect(filter('Channel')).toHaveAccessibleName('Channel: Northwind Partners');
    expect(screen.queryByRole('rowheader', { name: 'Acme' })).not.toBeInTheDocument();
    expect(screen.getByRole('rowheader', { name: 'Globex' })).toBeInTheDocument();
    await waitFor(() => expect(window.location.search).toBe('?channel=Northwind+Partners'));

    await userEvent.click(screen.getByRole('checkbox', { name: 'Northwind Partners' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Direct' }));

    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
    expect(screen.queryByRole('rowheader', { name: 'Globex' })).not.toBeInTheDocument();
  });

  it('drops a channel its link names that no company came through', () => {
    window.history.replaceState(null, '', '/admin/dashboard?channel=Gone+Agency');

    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(filter('Channel')).toHaveAccessibleName('Channel');
    expect(screen.getByRole('rowheader', { name: 'Acme' })).toBeInTheDocument();
    expect(screen.getByRole('rowheader', { name: 'Globex' })).toBeInTheDocument();
  });

  it('splits the tiles between the companies that came directly and every agency’s clients, as the filters narrow them', async () => {
    const channelled = {
      ...data,
      tenants: [data.tenants[0], { ...data.tenants[1], channel: 'Northwind Partners' }],
      snapshot: {
        ...data.snapshot,
        companies: 3,
        agencyClients: 2,
        segments: buildSegmentCounts({ customer: { companies: 3, agencyClients: 2 } }),
      },
    };
    render(<Dashboard paths={paths} data={channelled} now={now} />);

    expect(tile('Companies').getByText('3')).toBeInTheDocument();
    expect(tile('Companies').getByText('Direct 1 · Agencies 2')).toBeInTheDocument();
    expect(tile('Average workers').getByText('Direct 2 · Agencies 3')).toBeInTheDocument();
    expect(tile('Worker hours').getByText('Direct 96 · Agencies 48')).toBeInTheDocument();
    expect(tile('Busy hours').getByText('Direct 48 · Agencies 48')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('Direct 20 · Agencies 38')).toBeInTheDocument();
    expect(tile('People').queryByText(/Agencies/)).not.toBeInTheDocument();

    await userEvent.type(screen.getByRole('searchbox', { name: 'Search companies' }), 'acm');

    expect(tile('Companies').getByText('Direct 1 · Agencies 0')).toBeInTheDocument();
    expect(tile('Average workers').getByText('Direct 2 · Agencies 0')).toBeInTheDocument();
    expect(tile('Worker hours').getByText('Direct 96 · Agencies 0')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('Direct 20 · Agencies 0')).toBeInTheDocument();
  });

  it('leaves the tiles unsplit while no company came through an agency, and has no agency cost even when its link sorts by it', () => {
    window.history.replaceState(null, '', '/admin/dashboard?sort=agencyCostCents.desc');

    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(screen.queryByText(/^Direct .* · Agencies /)).not.toBeInTheDocument();
    expect(screen.queryByRole('columnheader', { name: 'Agency session cost' })).not.toBeInTheDocument();
    expect(screen.queryByRole('region', { name: 'Agency session cost' })).not.toBeInTheDocument();
    expect(screen.getByRole('columnheader', { name: 'Company' })).toHaveAttribute('aria-sort', 'ascending');
  });

  it('shows the platform tiles and says so when no usage has been measured yet', () => {
    render(<Dashboard paths={paths} data={{ ...data, tenants: [], days: [], measuredThrough: null }} now={now} />);

    expect(screen.getByText(/No usage has been measured yet/)).toBeInTheDocument();
    expect(tile('People').getByText('14')).toBeInTheDocument();
  });
});

describe('Dashboard, a period still under way', () => {
  // Eleven hours of the 16th are measured: half of what the whole 15th and 9th did.
  const underWay: DashboardData = {
    ...data,
    tenants: [buildTenant({ id: 1, name: 'Acme' })],
    days: [
      buildUsageDay({ day: '2026-10-09', sessionsSucceeded: 30 }),
      buildUsageDay({ day: '2026-10-15', sessionsSucceeded: 40 }),
      buildUsageDay({ day: '2026-10-16', hours: 11, offeredSeconds: 4 * 11 * 3600, sessionsSucceeded: 20 }),
    ],
  };
  const firstHours = {
    days: [buildUsageDay({ day: '2026-10-15', hours: 11, offeredSeconds: 2 * 11 * 3600, sessionsSucceeded: 10 })],
  };

  beforeEach(() => {
    window.history.replaceState(null, '', '/admin/dashboard?grain=day');
  });

  it('compares today with as many hours of the other day, not with all of it', async () => {
    const fetchSpy = answerFetch({
      'GET /admin/dashboard/waits.json': [],
      'GET /admin/dashboard/first_hours.json': firstHours,
    });
    render(<Dashboard paths={paths} data={underWay} now={now} />);

    expect(screen.getByText('Fri, Oct 16, 2026 · to date (11 of 24 hours) · 1 of 1 company')).toBeInTheDocument();
    expect(screen.getByText('Change vs Thu, Oct 15, 2026, up to 11:00 UTC')).toBeInTheDocument();
    expect(tile('Successful sessions').getByText('…')).toBeInTheDocument();
    expect(await tile('Successful sessions').findByText('▲ +100%')).toBeInTheDocument();
    expect(tile('Worker hours').getByText('▲ +100%')).toBeInTheDocument();
    expect(tile('Average workers').getByText('▲ +2')).toBeInTheDocument();
    const asked = fetchSpy.mock.calls.map(([url]) => String(url));
    expect(asked).toContain('/admin/dashboard/first_hours.json?day=2026-10-15&hours=11');
    expect(asked).toContain('/admin/dashboard/waits.json?from=2026-10-15&to=2026-10-15&hours=11');
  });

  it('cuts the last day of a week alone, and keeps the days before it whole', async () => {
    window.history.replaceState(null, '', '/admin/dashboard');
    answerFetch({
      'GET /admin/dashboard/waits.json': [],
      'GET /admin/dashboard/first_hours.json': { days: [buildUsageDay({ day: '2026-10-09', sessionsSucceeded: 5 })] },
    });
    const days = [...underWay.days, buildUsageDay({ day: '2026-10-08', sessionsSucceeded: 15 })];
    render(<Dashboard paths={paths} data={{ ...underWay, days }} now={now} />);

    expect(screen.getByText('Change vs Oct 5 – Oct 9, 2026, up to 11:00 UTC')).toBeInTheDocument();
    expect(await tile('Successful sessions').findByText('▲ +200%')).toBeInTheDocument();
  });

  it('shows no change and says so when those hours cannot be loaded', async () => {
    answerFetch({
      'GET /admin/dashboard/waits.json': [],
      'GET /admin/dashboard/first_hours.json': jsonResponse({}, 500),
    });
    render(<Dashboard paths={paths} data={underWay} now={now} />);

    expect(await screen.findByRole('alert')).toHaveTextContent('figures to compare with could not be loaded');
    expect(tile('Successful sessions').getByText('20')).toBeInTheDocument();
    expect(tile('Successful sessions').queryByText(/%$/)).not.toBeInTheDocument();
  });
});

describe('Dashboard, what we bill where we host', () => {
  const HOUR = 3600;
  // Acme pays by card all week; Initech ends its trial at noon on the 14th and
  // pays through AWS from 12:30; Globex is managed, without a limit.
  const priced: DashboardData = {
    tenants: [
      buildTenant({ id: 1, name: 'Acme' }),
      buildTenant({ id: 2, name: 'Globex', accountType: 'managed', billingMethod: null }),
      buildTenant({ id: 3, name: 'Initech', billingMethod: 'saas_aws_marketplace' }),
    ],
    days: [
      buildUsageDay({ companyId: 1, day: '2026-10-07', billedStripeSeconds: 48 * HOUR }),
      buildUsageDay({ companyId: 1, day: '2026-10-14', billedStripeSeconds: 96 * HOUR }),
      buildUsageDay({
        companyId: 2,
        day: '2026-10-15',
        offeredSeconds: 0,
        unlimitedSeconds: 24 * HOUR,
        limitMin: null,
        limitMax: null,
        billingClass: 'managed',
        managedSeconds: 48 * HOUR,
      }),
      buildUsageDay({ companyId: 3, day: '2026-10-13', billingClass: 'trial', trialSeconds: 96 * HOUR }),
      buildUsageDay({ companyId: 3, day: '2026-10-14', trialSeconds: 48 * HOUR, billedAwsSeconds: 46 * HOUR }),
    ],
    measuredThrough: '2026-10-16T11:00:00Z',
    snapshot: {
      companies: 3,
      members: 14,
      projects: 5,
      segments: buildSegmentCounts({ customer: { companies: 3, agencyClients: 0 } }),
    },
    pricing: { workerHourRate: 5 },
  };

  beforeEach(() => {
    answerFetch({ 'GET /admin/dashboard/waits.json': [] });
    window.history.replaceState(null, '', '/admin/dashboard');
  });

  it('splits worker hours by billing class and prices the billable and managed hours, per company and in total', async () => {
    render(<Dashboard paths={paths} data={priced} now={now} />);
    const headers = screen.getAllByRole('columnheader').map((header) => header.textContent ?? '');
    const under = (row: string, header: string) => within(rowOf(row)).getAllByRole('cell')[headers.indexOf(header) - 1];

    expect(headers.slice(headers.indexOf('Worker hours'), headers.indexOf('Busy hours'))).toEqual([
      'Worker hours',
      'Billable hours',
      'Trial hours',
      'Managed hours',
      'Not billed hours',
      'Expected revenue',
      'Managed cost',
    ]);
    expect(under('Acme', 'Billable hours')).toHaveTextContent(/^96/);
    expect(under('Acme', 'Expected revenue')).toHaveTextContent(/^\$480\.00/);
    expect(under('Initech', 'Trial hours')).toHaveTextContent(/^144/);
    expect(under('Initech', 'Not billed hours')).toHaveTextContent(/^2/);
    expect(under('Initech', 'Expected revenue')).toHaveTextContent(/^\$230\.00/);
    expect(under('Globex', 'Managed hours')).toHaveTextContent(/^48/);
    expect(under('Globex', 'Managed cost')).toHaveTextContent(/^\$240\.00/);
    expect(under('Globex', 'Expected revenue')).toHaveTextContent(/^\$0\.00/);
    expect(under('Total, companies shown', 'Billable hours')).toHaveTextContent(/^142/);
    expect(under('Total, companies shown', 'Expected revenue')).toHaveTextContent(/^\$710\.00/);
    expect(under('Total, companies shown', 'Managed cost')).toHaveTextContent(/^\$240\.00/);

    await userEvent.click(sortBy('Expected revenue'));

    expect(screen.getAllByRole('rowheader').map((cell) => cell.textContent)).toEqual([
      'Acme',
      'Initech',
      'Globex',
      'Total, companies shown',
    ]);
  });

  it('shows what we bill in tiles, by who invoices it, compared with the period before', () => {
    render(<Dashboard paths={paths} data={priced} now={now} />);

    expect(tile('Worker hours').getByText(/^142 billable · 144 trial · 48 managed/)).toBeInTheDocument();
    expect(tile('Worker hours').getByText(/2 not billed/)).toBeInTheDocument();
    const billing = within(screen.getByRole('group', { name: 'Billing' }));
    const billingTile = (name: string) => within(billing.getByRole('region', { name }));
    expect(billingTile('Billable hours').getByText('142')).toBeInTheDocument();
    expect(billingTile('Billable hours').getByText('▲ +196%')).toBeInTheDocument();
    expect(billingTile('Billable hours').getByText('Stripe 96 · AWS 46')).toBeInTheDocument();
    expect(billingTile('Expected revenue').getByText('$710.00')).toBeInTheDocument();
    expect(billingTile('Expected revenue').getByText('Stripe $480.00 · AWS $230.00')).toBeInTheDocument();
    expect(billingTile('Expected revenue').getByText('gross, at $5.00 a worker-hour')).toBeInTheDocument();
    expect(billingTile('Managed cost').getByText('$240.00')).toBeInTheDocument();
    expect(billingTile('Managed cost').getByText('48 managed hours at list price')).toBeInTheDocument();
    expect(screen.getByText(/^Billable hours at the list price of \$5\.00 a worker-hour, gross/)).toBeInTheDocument();
  });

  it('leaves out what we bill when the report prices nothing, and reads past a link that sorts by it', () => {
    window.history.replaceState(null, '', '/admin/dashboard?sort=expectedRevenue.desc');
    render(<Dashboard paths={paths} data={{ ...priced, pricing: undefined }} now={now} />);

    expect(screen.queryByRole('columnheader', { name: 'Expected revenue' })).not.toBeInTheDocument();
    expect(screen.queryByRole('group', { name: 'Billing' })).not.toBeInTheDocument();
    expect(tile('Worker hours').getByText('capacity offered by worker limits')).toBeInTheDocument();
    expect(screen.getAllByRole('rowheader').map((cell) => cell.textContent)).toEqual([
      'Acme',
      'Globex',
      'Initech',
      'Total, companies shown',
    ]);
  });
});

describe('Dashboard, an agency’s copy', () => {
  const agencyPaths = { base: '/agency/northwind/dashboard' };
  const clients: DashboardData = {
    ...data,
    tenants: [
      buildAgencyTenant({ id: 1, name: 'Acme', createdAt: '2026-03-09T22:15:00Z' }),
      buildAgencyTenant({ id: 2, name: 'Globex', createdAt: '2026-10-02T08:00:00Z', accountStatus: 'trial_active' }),
    ],
    days: [...data.days, buildUsageDay({ companyId: 1, day: '2026-10-16', billingClass: 'unlimited' as const })],
  };

  const costed: DashboardData = {
    ...clients,
    days: [...clients.days, buildUsageDay({ companyId: 1, day: '2026-10-06' })],
    agencyCosts: [
      buildAgencyCost({ companyId: 1, day: '2026-10-06', costCents: 500 }),
      buildAgencyCost({ companyId: 1, day: '2026-10-14', costCents: 1_250 }),
      buildAgencyCost({ companyId: 1, day: '2026-10-15', costCents: 250 }),
      buildAgencyCost({ companyId: 2, day: '2026-10-15', costCents: 4_000 }),
    ],
  };

  beforeEach(() => {
    answerFetch({
      'GET /agency/northwind/dashboard/waits.json': [],
      'GET /agency/northwind/dashboard/first_hours.json': { days: [], agencyCosts: [] },
    });
    window.history.replaceState(null, '', '/agency/northwind/dashboard');
  });

  it("adds what its own people's sessions cost in each client, summed over the period and compared with the one before", async () => {
    render(<Dashboard paths={agencyPaths} data={costed} now={now} variant="agency" />);
    const headers = screen.getAllByRole('columnheader').map((header) => header.textContent ?? '');
    const costOf = (row: string) => within(rowOf(row)).getAllByRole('cell')[headers.indexOf('Agency session cost') - 1];

    expect(costOf('Acme')).toHaveTextContent(/^\$15\.00/);
    expect(await within(costOf('Acme')).findByText('▲ +200%')).toBeInTheDocument();
    expect(costOf('Globex')).toHaveTextContent(/^\$40\.00/);
    expect(costOf('Total, all companies')).toHaveTextContent(/^\$55\.00/);
    expect(tile('Agency session cost').getByText('$55.00')).toBeInTheDocument();
    expect(tile('Agency session cost').getByText('▲ +1000%')).toBeInTheDocument();

    await showMonth();

    expect(costOf('Acme')).toHaveTextContent(/^\$20\.00/);
  });

  it("sorts its clients by what its own people's sessions cost there", async () => {
    render(<Dashboard paths={agencyPaths} data={costed} now={now} variant="agency" />);
    const companiesInOrder = () => screen.getAllByRole('rowheader').map((cell) => cell.textContent);

    await userEvent.click(sortBy('Agency session cost'));
    expect(companiesInOrder()).toEqual(['Globex', 'Acme', 'Total, all companies']);

    await userEvent.click(sortBy('Agency session cost'));
    expect(companiesInOrder()).toEqual(['Acme', 'Globex', 'Total, all companies']);
  });

  it('never splits its tiles by channel', () => {
    const channelled = { ...costed, tenants: [costed.tenants[0], { ...costed.tenants[1], channel: 'Northwind' }] };

    render(<Dashboard paths={agencyPaths} data={channelled} now={now} variant="agency" />);

    expect(screen.queryByText(/Agencies/)).not.toBeInTheDocument();
  });

  it('leaves out the columns, tiles and filters that are ours alone', () => {
    render(
      <Dashboard
        paths={agencyPaths}
        data={{ ...clients, pricing: { workerHourRate: 5 } }}
        now={now}
        variant="agency"
      />,
    );

    const headers = screen.getAllByRole('columnheader').map((header) => header.textContent);
    expect(headers).toContain('Account status');
    expect(headers).not.toContain('Account type');
    expect(headers).not.toContain('Billing method');
    expect(headers).not.toContain('Channel');
    expect(headers).not.toContain('Billable hours');
    expect(headers).not.toContain('Expected revenue');
    expect(headers).not.toContain('Managed cost');
    expect(screen.queryByRole('group', { name: 'Billing' })).not.toBeInTheDocument();
    const filters = within(screen.getByRole('group', { name: 'Filters' }));
    expect(filters.getAllByRole('button').map((button) => button.textContent)).toEqual([
      'Account status',
      'Account created',
    ]);
  });

  it('counts its clients by status without saying who pays us or what runs unbilled', () => {
    render(<Dashboard paths={agencyPaths} data={clients} now={now} variant="agency" />);

    expect(tile('Companies').getByText('1 active · 1 trial')).toBeInTheDocument();
    expect(tile('Companies').queryByText(/not billed/)).not.toBeInTheDocument();
    expect(tile('Average workers').queryByText(/paying|managed|not billed/)).not.toBeInTheDocument();
    expect(tile('Busy hours').getByText('workers actually running')).toBeInTheDocument();
    expect(screen.getByText('People and Projects always count all your clients.')).toBeInTheDocument();
    expect(screen.getByText('A client counts only for the days it was your client.')).toBeInTheDocument();
    expect(screen.queryByText(/Not billed/)).not.toBeInTheDocument();
  });

  it('reads past the filters and the sort its link names for columns it does not have', () => {
    window.history.replaceState(
      null,
      '',
      '/agency/northwind/dashboard?type=managed&billing=none&sort=accountType.desc',
    );

    render(<Dashboard paths={agencyPaths} data={clients} now={now} variant="agency" />);

    expect(screen.getAllByRole('rowheader').map((cell) => cell.textContent)).toEqual([
      'Acme',
      'Globex',
      'Total, all companies',
    ]);
  });

  it('opens a client from its own copy, without a company record or a billing class', async () => {
    const fetchSpy = answerFetch({
      'GET /agency/northwind/dashboard/waits.json': [],
      'GET /agency/northwind/dashboard/companies/:id.json': buildCompanyBreakdown(),
    });
    render(<Dashboard paths={agencyPaths} data={clients} now={now} variant="agency" timeZone="UTC" />);

    await userEvent.click(screen.getByRole('button', { name: 'Acme' }));
    const dialog = within(screen.getByRole('dialog', { name: 'Acme' }));

    expect(await dialog.findByRole('region', { name: 'Waited over 30 s' })).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledWith(
      '/agency/northwind/dashboard/companies/1.json?from=2026-10-12&to=2026-10-18&time_zone=UTC',
      expect.objectContaining({ headers: { Accept: 'application/json' } }),
    );
    expect(dialog.queryByRole('link', { name: 'Company record' })).not.toBeInTheDocument();
    expect(dialog.queryByText(/Not billed|Paying/)).not.toBeInTheDocument();
  });
});

describe('Dashboard, choosing columns', () => {
  const columnsButton = () => screen.getByRole('button', { name: /^Columns/ });
  const headers = () => screen.getAllByRole('columnheader').map((header) => header.textContent ?? '');

  beforeEach(() => {
    answerFetch({ 'GET /admin/dashboard/waits.json': [] });
    window.history.replaceState(null, '', '/admin/dashboard');
    window.localStorage.clear();
  });

  afterEach(() => window.localStorage.clear());

  it('offers the columns of this copy in groups, all shown at first', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(columnsButton());

    expect(
      within(screen.getByRole('group', { name: 'Queue' })).getByRole('checkbox', { name: 'p95 wait' }),
    ).toBeChecked();
    expect(within(screen.getByRole('group', { name: 'Sessions' })).getAllByRole('checkbox')).toHaveLength(2);
    expect(screen.queryByRole('checkbox', { name: 'Billable hours' })).not.toBeInTheDocument();
    expect(screen.queryByRole('checkbox', { name: 'Agency session cost' })).not.toBeInTheDocument();
    expect(screen.queryByRole('checkbox', { name: 'Company' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Show all' })).toBeDisabled();
  });

  it('hides a column from the header, every row and the total, and remembers it in this browser', async () => {
    const { unmount } = render(<Dashboard paths={paths} data={data} now={now} />);

    await userEvent.click(columnsButton());
    await userEvent.click(screen.getByRole('checkbox', { name: 'Successful sessions' }));

    expect(headers()).not.toContain('Successful sessions');
    expect(within(rowOf('Acme')).getAllByRole('cell')).toHaveLength(headers().length - 1);
    expect(within(rowOf('Total, companies shown')).getAllByRole('cell')).toHaveLength(headers().length - 1);
    expect(columnsButton()).toHaveTextContent('Columns: 1 hidden');

    unmount();
    render(<Dashboard paths={paths} data={data} now={now} />);

    expect(headers()).not.toContain('Successful sessions');
    expect(headers()).toContain('Failed sessions');
  });

  it('shows every column again with Show all', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await userEvent.click(columnsButton());
    await userEvent.click(screen.getByRole('checkbox', { name: 'Utilization' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Busy hours' }));
    expect(headers()).not.toContain('Busy hours');

    await userEvent.click(screen.getByRole('button', { name: 'Show all' }));

    expect(headers()).toEqual(expect.arrayContaining(['Utilization', 'Busy hours']));
    expect(columnsButton()).toHaveTextContent(/^Columns$/);
  });

  it('goes back to sorting by company when the sorted column is hidden', async () => {
    render(<Dashboard paths={paths} data={data} now={now} />);
    await userEvent.click(screen.getByRole('button', { name: 'Successful sessions' }));

    await userEvent.click(columnsButton());
    await userEvent.click(screen.getByRole('checkbox', { name: 'Successful sessions' }));

    expect(screen.getByRole('columnheader', { name: 'Company' })).toHaveAttribute('aria-sort', 'ascending');
  });
});
