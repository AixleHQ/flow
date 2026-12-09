import type { AgentCredential } from '@/types/generated';

import { formatExpiresIn, formatRelativeDay, formatUiDay, formatUiDayTime } from 'shared/lib/formatDate';
import { AGENT_RUNTIMES, isAgentType } from 'shared/ui/agentRuntimes';

export type RuntimeStatus = 'connected' | 'expiring' | 'signin' | 'limit';

export function runtimeStatus(credential: AgentCredential): RuntimeStatus {
  if (credential.connectionStatus === 'error' || credential.connectionStatus === 'expired') return 'signin';
  if (credential.launchable === false || credential.reauthRequired) return 'signin';
  if (credential.quotaExhaustedUntil) return 'limit';
  if (credential.connectionStatus === 'expiring') return 'expiring';
  return 'connected';
}

export const isRunnable = (status: RuntimeStatus) => status === 'connected' || status === 'expiring';

export const STATUS_LABELS: Record<RuntimeStatus, string> = {
  connected: 'Connected',
  expiring: 'Expiring soon',
  signin: 'Sign-in required',
  limit: 'Limit reached',
};

// A usage limit resets on its own, so signing in again is offered only where it can fix something.
export function actionLabel(status: RuntimeStatus): string | null {
  if (status === 'signin') return 'Sign in again';
  if (status === 'expiring') return 'Renew';
  return null;
}

export function statusLine(credential: AgentCredential, status: RuntimeStatus, now: Date = new Date()): string {
  switch (status) {
    case 'signin': {
      const lapsed = credential.loginExpiresAt ?? credential.expiresAt;
      return lapsed ? `Skipped · sign-in expired ${formatUiDay(lapsed, now)}` : 'Skipped · sign-in expired';
    }
    case 'limit':
      return `Skipped · limit resets ${formatUiDayTime(credential.quotaExhaustedUntil, now)}`;
    case 'expiring':
      return `Sign-in expires ${formatExpiresIn(credential.loginExpiresAt ?? credential.expiresAt, now)}`;
    default:
      return credential.lastUsedAt ? `Last used ${formatRelativeDay(credential.lastUsedAt, now)}` : 'Not used yet';
  }
}

export function skipReason(credential: AgentCredential): string {
  const vendor = isAgentType(credential.agentType) ? AGENT_RUNTIMES[credential.agentType].vendor : 'The provider';
  return (
    `${vendor} rejected the saved sign-in. It may have expired or been revoked. ` +
    'Flow skips this runtime until you sign in again.'
  );
}

export function skippedAhead(
  credentials: AgentCredential[],
  firstType: string | null | undefined,
): AgentCredential[] {
  const firstIndex = credentials.findIndex((c) => c.agentType === firstType);
  if (firstIndex <= 0) return [];
  return credentials.slice(0, firstIndex).filter((c) => !isRunnable(runtimeStatus(c)));
}

export function skippedSubject(names: string[]): { subject: string; verb: 'is' | 'are' } {
  if (names.length <= 1) return { subject: names[0] ?? '', verb: 'is' };
  return { subject: `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`, verb: 'are' };
}
