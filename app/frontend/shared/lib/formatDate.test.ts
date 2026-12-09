import { describe, expect, it } from 'vitest';

import {
  formatCalendarDay,
  formatDate,
  formatExpiresIn,
  formatExpiry,
  formatMonthDay,
  formatRelativeDay,
  formatUiDay,
  formatUiDayTime,
  parseDate,
} from './formatDate';

describe('parseDate', () => {
  it('parses ISO8601', () => {
    expect(parseDate('2026-02-28T13:41:06Z')?.getUTCFullYear()).toBe(2026);
  });

  it('parses Ruby default format "YYYY-MM-DD HH:MM:SS UTC"', () => {
    const d = parseDate('2026-02-28 13:41:06 UTC');
    expect(d).not.toBeNull();
    expect(d?.getUTCFullYear()).toBe(2026);
  });

  it('returns null for null/undefined/garbage', () => {
    expect(parseDate(null)).toBeNull();
    expect(parseDate(undefined)).toBeNull();
    expect(parseDate('nonsense')).toBeNull();
  });
});

describe('formatDate', () => {
  it('returns an em dash for null', () => {
    expect(formatDate(null)).toBe('—');
  });
});

describe('formatMonthDay', () => {
  it('names the day without the year', () => {
    const text = formatMonthDay('2026-11-14T12:00:00Z');
    expect(text).toContain('14');
    expect(text).not.toContain('2026');
  });

  it('returns an em dash for nothing', () => {
    expect(formatMonthDay(null)).toBe('—');
  });
});

describe('formatCalendarDay', () => {
  it('shows the day it names in every time zone', () => {
    expect(formatCalendarDay('2026-11-28')).toMatch(/28/);
    expect(formatCalendarDay('2026-11-28')).not.toMatch(/27/);
  });

  it('returns an em dash for nothing', () => {
    expect(formatCalendarDay(null)).toBe('—');
  });
});

describe('formatExpiry', () => {
  const now = new Date('2026-09-29T10:00:00Z');

  it('says how long an 8-hour token has left, so a renewal is visible the same day', () => {
    expect(formatExpiry('2026-09-29T17:00:00Z', now)).toMatch(/^in 7 h \(.+\)$/);
    expect(formatExpiry('2026-09-29T10:25:00Z', now)).toMatch(/^in 25 min \(.+\)$/);
  });

  it('says a lapsed token has expired', () => {
    expect(formatExpiry('2026-09-29T09:00:00Z', now)).toMatch(/^expired /);
  });

  it('falls back to date and time beyond a day, and an em dash for nothing', () => {
    expect(formatExpiry('2026-11-02T02:16:00Z', now)).toMatch(/2026/);
    expect(formatExpiry(null, now)).toBe('—');
  });
});

describe('UI-language dates', () => {
  const now = new Date(2026, 11, 8, 15, 47);

  it('writes a day in English and leaves the year off when it is the current one', () => {
    expect(formatUiDay(new Date(2026, 9, 21).toISOString(), now)).toBe('Oct 21');
    expect(formatUiDay(new Date(2025, 5, 29).toISOString(), now)).toBe('Jun 29, 2025');
    expect(formatUiDay(null, now)).toBe('—');
  });

  it('writes a day with its time on a 12-hour clock', () => {
    expect(formatUiDayTime(new Date(2026, 11, 8, 16, 5).toISOString(), now)).toBe('Dec 8, 4:05 PM');
  });

  it('is relative inside a week and a plain day beyond it', () => {
    expect(formatRelativeDay(new Date(2026, 11, 8, 1, 0).toISOString(), now)).toBe('today');
    expect(formatRelativeDay(new Date(2026, 11, 7, 23, 0).toISOString(), now)).toBe('yesterday');
    expect(formatRelativeDay(new Date(2026, 11, 5, 9, 0).toISOString(), now)).toBe('3 days ago');
    expect(formatRelativeDay(new Date(2026, 10, 20, 9, 0).toISOString(), now)).toBe('Nov 20');
  });

  it('says how long until a time, in minutes, then hours, then a day', () => {
    expect(formatExpiresIn(new Date(2026, 11, 8, 16, 5).toISOString(), now)).toBe('in 18 min');
    expect(formatExpiresIn(new Date(2026, 11, 8, 20, 47).toISOString(), now)).toBe('in 5 h');
    expect(formatExpiresIn(new Date(2026, 11, 13, 20, 20).toISOString(), now)).toBe('on Dec 13');
    expect(formatExpiresIn(new Date(2026, 11, 8, 15, 0).toISOString(), now)).toBe('now');
  });
});
