import { describe, expect, it } from 'vitest';

import {
  admissionWaitLine,
  isWaitingForCluster,
  isWaitingForProvisioning,
  isWaitingForRunner,
  isWaitingForSlot,
  launchWaitMessage,
  ordinal,
  shortWait,
  waitedFor,
} from './launchStatus';

describe('launchWaitMessage', () => {
  it('blames the queue only when the session is actually behind others', () => {
    expect(launchWaitMessage('queued_for_slot')).toBe('Waiting for a free session slot');
    expect(isWaitingForSlot('queued_for_slot')).toBe(true);
  });

  // The bug: a granted slot coming up is still `queued`, and both screens read
  // that as a full pool.
  it('says a granted slot is starting rather than waiting for capacity', () => {
    expect(launchWaitMessage('starting')).toBe('Starting session…');
    expect(launchWaitMessage('starting', 'authentication')).toBe('Starting authentication session…');
    expect(isWaitingForSlot('starting')).toBe(false);
  });

  it('names the cluster when the cluster is what has no room', () => {
    expect(launchWaitMessage('cluster_capacity')).toBe('Waiting for cluster capacity');
    expect(launchWaitMessage('namespace_quota')).toBe('Waiting for cluster capacity');
    expect(isWaitingForCluster('namespace_quota')).toBe(true);
  });

  it("names a free machine, not the cluster, when every machine of the session's runner is busy", () => {
    expect(launchWaitMessage('runner_capacity')).toBe('Waiting for a free machine');
    expect(launchWaitMessage('runner_capacity', 'authentication')).toBe('Waiting for a free machine');
    expect(isWaitingForRunner('runner_capacity')).toBe(true);
    expect(isWaitingForCluster('runner_capacity')).toBe(false);
    expect(isWaitingForRunner('cluster_capacity')).toBe(false);
  });

  it('says a workspace is starting, not that a machine is busy, while the platform builds one', () => {
    expect(launchWaitMessage('runner_provisioning')).toBe('Starting a workspace');
    expect(isWaitingForProvisioning('runner_provisioning')).toBe(true);
    expect(isWaitingForRunner('runner_provisioning')).toBe(false);
    expect(isWaitingForProvisioning('runner_capacity')).toBe(false);
  });

  it('does not invent a queue for a session with no admission at all', () => {
    expect(launchWaitMessage(null)).toBe('Starting session…');
    expect(isWaitingForSlot(null)).toBe(false);
    expect(isWaitingForCluster(undefined)).toBe(false);
  });
});

describe('admissionWaitLine', () => {
  const wait = { position: 3, workers: 4, projectMax: 2 };

  it('UC-2.4: names a full company by its number of workers, with the place in line', () => {
    expect(admissionWaitLine({ ...wait, cause: 'company_full' })).toBe('All 4 of your workers are busy · 3rd in line');
    expect(admissionWaitLine({ ...wait, cause: 'company_full', workers: 1 })).toBe(
      'Your one worker is busy · 3rd in line',
    );
  });

  it('UC-2.5: names a project at its maximum by the maximum', () => {
    expect(admissionWaitLine({ ...wait, cause: 'project_max' })).toBe(
      'This project runs at most 2 at once · 3rd in line',
    );
  });

  it('UC-2.6: names idle workers kept for other projects', () => {
    expect(admissionWaitLine({ ...wait, cause: 'guaranteed_elsewhere' })).toBe(
      'The free workers are guaranteed to other projects · 3rd in line',
    );
  });

  it('gives only the place for a session the queue starts next, and nothing without a wait', () => {
    expect(admissionWaitLine({ ...wait, cause: null, position: 1 })).toBe('1st in line');
    expect(admissionWaitLine(null)).toBeNull();
  });
});

describe('ordinal', () => {
  it('says 1st, 2nd, 3rd, 4th, 11th, 12th, 13th, 21st, 112th', () => {
    expect([1, 2, 3, 4, 11, 12, 13, 21, 112].map(ordinal)).toEqual([
      '1st',
      '2nd',
      '3rd',
      '4th',
      '11th',
      '12th',
      '13th',
      '21st',
      '112th',
    ]);
  });
});

describe('waitedFor', () => {
  const now = Date.parse('2026-12-04T12:00:00Z');

  it('says how long in minutes, then hours', () => {
    expect(waitedFor('2026-12-04T11:59:40Z', now)).toBe('less than a minute');
    expect(waitedFor('2026-12-04T11:18:00Z', now)).toBe('42 minutes');
    expect(waitedFor('2026-12-04T09:55:00Z', now)).toBe('2 h 5 min');
  });

  it('says it short for a table cell', () => {
    expect(shortWait('2026-12-04T11:59:40Z', now)).toBe('<1 min');
    expect(shortWait('2026-12-04T11:51:00Z', now)).toBe('9 min');
    expect(shortWait('2026-12-04T09:55:00Z', now)).toBe('2 h 5 min');
  });
});
