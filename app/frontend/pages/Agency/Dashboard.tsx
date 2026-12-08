import { Head } from '@inertiajs/react';

import { AgencyLayout } from 'layouts/AgencyLayout';

import Dashboard from 'shared/components/TenantDashboard/Dashboard';
import type { DashboardData } from 'shared/components/TenantDashboard/types';
import { PageHeader } from 'shared/ui/PageHeader';

interface Props {
  report: DashboardData;
  base: string;
}

export default function AgencyDashboard({ report, base }: Props) {
  return (
    <AgencyLayout section="dashboard">
      <Head title="Dashboard" />
      <PageHeader title="Dashboard" subtitle="What your clients used, for the days they were your clients." />
      <Dashboard data={report} paths={{ base }} variant="agency" />
    </AgencyLayout>
  );
}
