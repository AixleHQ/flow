import { describe, expect, it } from 'vitest';

import { buildTriggerEmail } from 'test/factories/trigger';

import { emailFilterPredicate, emailOutcome, isSenderEntry } from './emailTrigger';

describe('emailTrigger', () => {
  it('takes an address or an @domain as a sender', () => {
    expect(isSenderEntry('alice@example.com')).toBe(true);
    expect(isSenderEntry('@example.com')).toBe(true);
    expect(isSenderEntry('example.com')).toBe(false);
    expect(isSenderEntry('alice@localhost')).toBe(false);
    expect(isSenderEntry('a@b@example.com')).toBe(false);
  });

  it('sends true and false as booleans only for the yes-or-no fields', () => {
    expect(emailFilterPredicate({ field: 'email.has_attachments', op: 'ne', value: 'false' })).toEqual({
      'email.has_attachments': { op: 'ne', value: false },
    });
    expect(emailFilterPredicate({ field: 'email.authenticated', op: 'eq', value: 'true' })).toEqual({
      'email.authenticated': true,
    });
    expect(emailFilterPredicate({ field: 'email.subject', op: 'eq', value: 'true' })).toEqual({
      'email.subject': 'true',
    });
    expect(emailFilterPredicate({ field: ' ', op: 'eq', value: 'x' })).toEqual({});
  });

  it('names what happened to an email', () => {
    expect(emailOutcome(buildTriggerEmail({ status: 'dropped', drop_reason: 'own_message' }))).toEqual({
      label: 'Sent by Flow',
      failed: true,
    });
    expect(emailOutcome(buildTriggerEmail({ status: 'dropped', drop_reason: 'new_reason' })).label).toBe('New reason');
    expect(emailOutcome(buildTriggerEmail({ outcome: 'filtered' }))).toEqual({ label: 'Filtered out', failed: false });
    expect(emailOutcome(buildTriggerEmail({ outcome: 'joined' })).label).toBe('Joined the run');
    expect(emailOutcome(buildTriggerEmail({ outcome: 'not_started' }))).toEqual({ label: 'Not started', failed: true });
    expect(emailOutcome(buildTriggerEmail({ outcome: null })).label).toBe('Accepted');
    expect(emailOutcome(buildTriggerEmail({ direction: 'out', status: 'delivered' }))).toEqual({
      label: 'Delivered',
      failed: false,
    });
    expect(emailOutcome(buildTriggerEmail({ direction: 'out', status: 'complained' }))).toEqual({
      label: 'Marked as spam',
      failed: true,
    });
  });
});
