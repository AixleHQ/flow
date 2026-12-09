import { describe, expect, it } from 'vitest';

import { buildAgentCredential as credential } from 'test/factories/agentCredential';

import { actionLabel, runtimeStatus, skippedAhead, skippedSubject, skipReason, statusLine } from './runtimeStatus';

describe('runtimeStatus', () => {
  it('is connected for a healthy login', () => {
    expect(runtimeStatus(credential())).toBe('connected');
  });

  it('is expiring while the login can still run', () => {
    expect(runtimeStatus(credential({ connectionStatus: 'expiring' }))).toBe('expiring');
  });

  it.each([
    { connectionStatus: 'error' as const },
    { connectionStatus: 'expired' as const, launchable: false },
    { launchable: false },
  ])('asks for a sign-in when %o', (overrides) => {
    expect(runtimeStatus(credential(overrides))).toBe('signin');
  });

  it('reports a usage limit, which the server also reports as not launchable', () => {
    expect(runtimeStatus(credential({ quotaExhaustedUntil: '2026-12-07T14:00:00Z', launchable: false }))).toBe(
      'limit',
    );
    expect(runtimeStatus(credential({ quotaExhaustedUntil: '2026-12-07T14:00:00Z', connectionStatus: 'error' }))).toBe(
      'signin',
    );
  });

  it('keeps a lapsed base token connected while a refresh token still renews it', () => {
    expect(runtimeStatus(credential({ connectionStatus: 'expired', launchable: true }))).toBe('connected');
  });

  it('keeps a working login connected though the server cannot renew it by itself', () => {
    expect(runtimeStatus(credential({ agentType: 'gemini_cli', reauthRequired: true }))).toBe('connected');
  });
});

describe('actionLabel', () => {
  it('offers a primary action only where signing in helps', () => {
    expect(actionLabel('connected')).toBeNull();
    expect(actionLabel('limit')).toBeNull();
    expect(actionLabel('signin')).toBe('Sign in again');
    expect(actionLabel('expiring')).toBe('Renew');
  });
});

describe('statusLine', () => {
  const now = new Date(2026, 11, 8, 15, 47);

  it('says when the runtime was last used, or that it has not been', () => {
    expect(statusLine(credential({ lastUsedAt: new Date(2026, 11, 7, 11, 20).toISOString() }), 'connected', now)).toBe(
      'Last used yesterday',
    );
    expect(statusLine(credential(), 'connected', now)).toBe('Not used yet');
  });

  it('says a skipped login lapsed, in an English date, and gives no date that has not come yet', () => {
    const lapsed = new Date(2026, 9, 21, 10, 0).toISOString();
    expect(statusLine(credential({ expiresAt: lapsed }), 'signin', now)).toBe('Skipped · sign-in expired Oct 21');
    const ahead = new Date(2026, 11, 20, 10, 0).toISOString();
    expect(statusLine(credential({ connectionStatus: 'error', loginExpiresAt: ahead }), 'signin', now)).toBe(
      'Skipped · sign-in no longer works',
    );
    expect(statusLine(credential(), 'signin', now)).toBe('Skipped · sign-in no longer works');
  });

  it('says when a usage limit resets and when a login runs out', () => {
    const resets = new Date(2026, 11, 9, 14, 0).toISOString();
    expect(statusLine(credential({ quotaExhaustedUntil: resets }), 'limit', now)).toBe(
      'Skipped · limit resets Dec 9, 2:00 PM',
    );
    const soon = new Date(2026, 11, 8, 16, 5).toISOString();
    expect(statusLine(credential({ loginExpiresAt: soon }), 'expiring', now)).toBe('Sign-in expires in 18 min');
  });
});

describe('skipReason', () => {
  const now = new Date(2026, 11, 8, 15, 47);

  it('names the vendor that rejected the login and keeps the raw error out', () => {
    const rejected = credential({ connectionStatus: 'error', refreshError: 'claudeAiOauth invalid_grant' });
    expect(skipReason(rejected, now)).toMatch(/^Anthropic rejected the saved sign-in\./);
    expect(skipReason(rejected, now)).not.toMatch(/invalid_grant/);
  });

  it('says a lapsed login expired, and otherwise that it can no longer start a session', () => {
    const lapsed = credential({ connectionStatus: 'expired', loginExpiresAt: new Date(2026, 9, 21).toISOString() });
    expect(skipReason(lapsed, now)).toMatch(/^The saved sign-in has expired\./);
    expect(skipReason(credential({ launchable: false }), now)).toMatch(/^The saved sign-in can no longer start/);
  });
});

describe('skippedAhead', () => {
  it('lists the broken runtimes above the one that starts the next step', () => {
    const broken = credential({ id: 1, agentType: 'claude_code', connectionStatus: 'error' });
    const fine = credential({ id: 2, agentType: 'codex' });
    const below = credential({ id: 3, agentType: 'cursor_cli', connectionStatus: 'error' });
    expect(skippedAhead([broken, fine, below], 'codex')).toEqual([broken]);
    expect(skippedAhead([fine, broken], 'codex')).toEqual([]);
    expect(skippedAhead([broken, fine], null)).toEqual([]);
  });
});

describe('skippedSubject', () => {
  it('reads as one name or a list of them', () => {
    expect(skippedSubject(['Claude Code'])).toEqual({ subject: 'Claude Code', verb: 'is' });
    expect(skippedSubject(['Claude Code', 'Codex'])).toEqual({ subject: 'Claude Code and Codex', verb: 'are' });
    expect(skippedSubject(['A', 'B', 'C'])).toEqual({ subject: 'A, B and C', verb: 'are' });
  });
});
