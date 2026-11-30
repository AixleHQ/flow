import { describe, expect, it } from 'vitest';

import { buildTriggerEmail } from 'test/factories/trigger';

import { addressPrefixError, emailFilterPredicate, emailOutcome, isSenderEntry } from './emailTrigger';

describe('emailTrigger', () => {
  it('takes a prefix of up to 24 lowercase letters, digits and dashes, or none', () => {
    expect(addressPrefixError('')).toBeNull();
    expect(addressPrefixError('q3-deck-review')).toBeNull();
    expect(addressPrefixError('a'.repeat(24))).toBeNull();
    expect(addressPrefixError('a'.repeat(25))).toBe('Use up to 24 lowercase letters, digits and dashes');
    expect(addressPrefixError('deck review')).not.toBeNull();
    expect(addressPrefixError('Deck')).not.toBeNull();
  });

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
