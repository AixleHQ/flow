import '@testing-library/jest-dom/vitest';
import { beforeEach, describe, expect, it } from 'vitest';

import { buildAgencyCost, buildAgencyTenant, buildUsageDay } from 'test/factories/adminDashboard';
import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, within } from 'test/renderPage';

import type { DashboardData } from 'shared/components/TenantDashboard/types';

import AgencyDashboard from './Dashboard';

const today = new Date().toISOString().slice(0, 10);
const report: DashboardData = {
  tenants: [buildAgencyTenant({ id: 41, name: 'Contoso' })],
  days: [buildUsageDay({ companyId: 41, day: today })],
  measuredThrough: null,
  snapshot: { companies: 1, members: 4, projects: 2 },
  agencyCosts: [buildAgencyCost({ companyId: 41, day: today, costCents: 1_250 })],
};

describe('Agency dashboard', () => {
  beforeEach(() => {
    window.history.replaceState(null, '', '/agency/northwind/dashboard');
  });

  it("shows the agency's clients in the console, reading their waits from the agency's own copy", async () => {
    const fetchSpy = answerFetch({ 'GET /agency/northwind/dashboard/waits.json': [] });
    const base = '/agency/northwind/dashboard';
    renderPage(<AgencyDashboard report={report} base={base} />, {
      props: { ...buildAgencyPageProps(), report, base },
      url: base,
    });

    expect(screen.getByRole('heading', { level: 1, name: 'Dashboard' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Dashboard' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('rowheader', { name: 'Contoso' })).toBeInTheDocument();
    expect(within(screen.getByRole('region', { name: 'People' })).getByText('4')).toBeInTheDocument();
    expect(within(screen.getByRole('region', { name: 'Agency session cost' })).getByText('$12.50')).toBeInTheDocument();
    expect(screen.queryByRole('columnheader', { name: 'Billing method' })).not.toBeInTheDocument();
    await expect.poll(() => fetchSpy.mock.calls.length).toBeGreaterThan(0);
    expect(String(fetchSpy.mock.calls[0][0])).toMatch(/^\/agency\/northwind\/dashboard\/waits\.json\?/);
  });
});
