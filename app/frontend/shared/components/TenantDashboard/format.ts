import type { AccountSegment, AccountStatus, AccountType, BillingClass, BillingMethod } from './types';

const whole = new Intl.NumberFormat('en-US', { maximumFractionDigits: 0 });
const tenths = new Intl.NumberFormat('en-US', { maximumFractionDigits: 1 });

/** Worker-hours: whole hours, with a tenth below ten so a light tenant does not read as zero. */
export const formatHours = (hours: number) => (hours < 10 ? tenths : whole).format(hours);

export const formatCount = (value: number) => whole.format(value);

/** Whether hours show as more than nothing once formatted to a tenth. */
export const showsHours = (hours: number) => hours >= 0.05;

const dollars = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 0 });
const cents = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', minimumFractionDigits: 2 });

/** US dollars: whole from a thousand up, with cents below. */
export const formatMoney = (amount: number) => (amount < 1000 ? cents : dollars).format(amount);

export const formatWorkers = (value: number) => (Number.isFinite(value) ? whole.format(value) : '∞');

export const formatAverageWorkers = (value: number) => (value > 0 && value < 0.05 ? '<0.1' : tenths.format(value));

export const formatPercent = (ratio: number | null) => (ratio === null ? '—' : `${Math.round(ratio * 100)}%`);

export function formatWait(seconds: number | null): string {
  if (seconds === null) return '—';
  if (seconds < 60) return `${Math.round(seconds)}s`;
  const minutes = seconds / 60;
  if (minutes < 60) return `${tenths.format(minutes)} min`;
  return `${Math.floor(minutes / 60)}h ${Math.round(minutes % 60)}m`;
}

/** A company's channel: the agency that brought it, or Direct. */
export const channelLabel = (channel: string | null) => channel ?? 'Direct';

type Tone = 'success' | 'warning' | 'danger' | 'info';

export const BILLING_LABELS: Record<BillingClass, { label: string; tone: Tone }> = {
  paying: { label: 'Paying', tone: 'success' },
  no_customer: { label: 'Not billed · no payer', tone: 'danger' },
  unlimited: { label: 'Not billed · no limit', tone: 'danger' },
  managed: { label: 'Free · managed', tone: 'info' },
  trial: { label: 'Trial', tone: 'info' },
  blocked: { label: 'Blocked', tone: 'danger' },
  inactive: { label: 'Inactive', tone: 'warning' },
  not_metered: { label: 'Not metered', tone: 'info' },
};

export const ACCOUNT_STATUS_LABELS: Record<AccountStatus, { label: string; tone: Tone }> = {
  active_customer: { label: 'Active Customer', tone: 'success' },
  trial_active: { label: 'Trial – Active', tone: 'info' },
  trial_expired: { label: 'Trial – Expired', tone: 'warning' },
  canceled: { label: 'Canceled Customer', tone: 'warning' },
  locked_nonpayment: { label: 'Account Locked – nonpayment', tone: 'danger' },
  pending_activation: { label: 'Pending activation', tone: 'info' },
  active_internal: { label: 'Active Internal', tone: 'info' },
  active_partner: { label: 'Active Partner', tone: 'success' },
  pending_deletion: { label: 'Pending Deletion', tone: 'danger' },
  inactive: { label: 'Inactive', tone: 'warning' },
};

export const ACCOUNT_SEGMENT_LABELS: Record<AccountSegment, string> = {
  customer: 'Customer',
  internal: 'Internal',
  partner: 'Partner',
};

export const ACCOUNT_TYPE_LABELS: Record<AccountType, string> = {
  paid: 'Paid Account',
  managed: 'Managed by Aixle',
};

export const BILLING_METHOD_LABELS: Record<BillingMethod, string> = {
  saas_stripe: 'SaaS – Stripe',
  saas_aws_marketplace: 'SaaS – AWS Marketplace',
  self_hosted_aws_marketplace: 'Self-Hosted – AWS Marketplace',
};
