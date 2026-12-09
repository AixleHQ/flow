import { ACCOUNT_STATUS_LABELS } from 'shared/components/TenantDashboard/format';
import type { AccountStatus } from 'shared/components/TenantDashboard/types';
import { StatusBadge } from 'shared/ui/StatusBadge';

export function AccountStatusBadge({ status }: { status: AccountStatus }) {
  const { label, tone } = ACCOUNT_STATUS_LABELS[status];
  return <StatusBadge tone={tone}>{label}</StatusBadge>;
}
