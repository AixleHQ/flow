import type { AgentCredential } from '@/types/generated';

import { formatExpiresIn, formatRelativeDay, formatUiDay, formatUiDayTime, parseDate } from 'shared/lib/formatDate';
import { AGENT_RUNTIMES, isAgentType } from 'shared/ui/agentRuntimes';

export type RuntimeStatus = 'connected' | 'expiring' | 'signin' | 'limit';

export function runtimeStatus(credential: AgentCredential): RuntimeStatus {
  // `launchable` is the server's own test (AgentCredential#launchable?, which RuntimeOrder.pick runs):
  // an `expired` base token that a refresh token can still renew is launchable, and steps run on it.
  // A login under a quota hold is reported as not launchable too, so the hold is read first.
  // `reauthRequired` is no signal here: it is true for every runtime the server cannot renew by itself.
  if (credential.connectionStatus === 'error') return 'signin';
  if (credential.quotaExhaustedUntil) return 'limit';
  if (credential.launchable === false) return 'signin';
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

// A usage limit resets on its own, so the row offers no button for it; signing in with another
// account still clears it, and the details panel offers that.
export function actionLabel(status: RuntimeStatus): string | null {
  if (status === 'signin') return 'Sign in again';
  if (status === 'expiring') return 'Renew';
  return null;
}

export function statusLine(credential: AgentCredential, status: RuntimeStatus, now: Date = new Date()): string {
  switch (status) {
    case 'signin': {
      const lapsed = lapsedAt(credential, now);
      return lapsed ? `Skipped · sign-in expired ${formatUiDay(lapsed, now)}` : 'Skipped · sign-in no longer works';
    }
    case 'limit':
      return `Skipped · limit resets ${formatUiDayTime(credential.quotaExhaustedUntil, now)}`;
    case 'expiring':
      return `Sign-in expires ${formatExpiresIn(credential.loginExpiresAt ?? credential.expiresAt, now)}`;
    default:
      return credential.lastUsedAt ? `Last used ${formatRelativeDay(credential.lastUsedAt, now)}` : 'Not used yet';
  }
}

function lapsedAt(credential: AgentCredential, now: Date): string | null {
  const expiry = credential.loginExpiresAt ?? credential.expiresAt;
  const date = parseDate(expiry);
  return date && date <= now ? expiry : null;
}

export function skipReason(credential: AgentCredential, now: Date = new Date()): string {
  const until = 'Flow skips this runtime until you sign in again.';
  if (credential.connectionStatus === 'error') {
    const vendor = isAgentType(credential.agentType) ? AGENT_RUNTIMES[credential.agentType].vendor : 'The provider';
    return `${vendor} rejected the saved sign-in. It may have expired or been revoked. ${until}`;
  }
  if (lapsedAt(credential, now)) return `The saved sign-in has expired. ${until}`;
  return `The saved sign-in can no longer start a session. ${until}`;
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
