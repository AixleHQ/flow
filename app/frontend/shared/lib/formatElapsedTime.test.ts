import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { formatElapsedSeconds, formatElapsedTime } from './formatElapsedTime';

describe('formatElapsedTime', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-06-25T12:00:00Z'));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('formats the seconds bucket', () => {
    expect(formatElapsedTime('2026-06-25T11:59:30Z')).toBe('30s');
  });

  it('formats the minutes bucket', () => {
    expect(formatElapsedTime('2026-06-25T11:58:00Z')).toBe('2m 0s');
  });

  it('formats the hours bucket', () => {
    expect(formatElapsedTime('2026-06-25T09:30:00Z')).toBe('2h 30m');
  });

  it('measures against the given now instead of the clock', () => {
    const now = new Date('2026-06-25T12:00:45Z').getTime();
    expect(formatElapsedTime('2026-06-25T11:59:30Z', now)).toBe('1m 15s');
  });

  it('formats a span of seconds', () => {
    expect(formatElapsedSeconds(45)).toBe('45s');
    expect(formatElapsedSeconds(1800)).toBe('30m 0s');
    expect(formatElapsedSeconds(9000)).toBe('2h 30m');
  });
});
