import { describe, expect, it } from 'vitest';

import { formatWait, waitsByHourOfDay, waitsOverTime } from './workerWaits';

/** An hour of the reader's own day, whatever time zone the tests run in. */
const at = (day: number, hour: number) => new Date(2026, 10, day, hour).toISOString();
const waits = (day: number, hour: number, sessions: number, seconds: number) => ({
  at: at(day, hour),
  sessions,
  seconds,
});

const PERIOD = { from: '2026-11-02', to: '2026-11-08' };

describe('waitsOverTime', () => {
  it('adds up each of the reader’s days and keeps the days nothing waited on', () => {
    const bars = waitsOverTime([waits(3, 10, 2, 600), waits(3, 15, 1, 300), waits(5, 9, 4, 1200)], 'day', PERIOD);
    const byLabel = new Map(bars.map((bar) => [bar.label, bar]));

    expect(byLabel.get('Nov 3')).toMatchObject({ sessions: 3, seconds: 900 });
    expect(byLabel.get('Nov 4')).toMatchObject({ sessions: 0, seconds: 0 });
    expect(byLabel.get('Nov 5')).toMatchObject({ sessions: 4, seconds: 1200 });
  });

  it('gives a wait that falls outside the period on the reader’s calendar a bar of its own', () => {
    const bars = waitsOverTime([waits(10, 1, 1, 60)], 'day', PERIOD);

    expect(bars.at(-1)).toMatchObject({ label: 'Nov 10', sessions: 1, seconds: 60 });
  });

  it('starts weeks on Monday and names months', () => {
    const hours = [waits(8, 10, 1, 60), waits(9, 10, 1, 120)];

    const weeks = waitsOverTime(hours, 'week', { from: '2026-11-03', to: '2026-11-11' });
    expect(weeks.map((bar) => [bar.label, bar.seconds])).toEqual([
      ['Nov 2', 60],
      ['Nov 9', 120],
    ]);
    const months = waitsOverTime(hours, 'month', { from: '2026-11-03', to: '2026-11-11' });
    expect(months.map((bar) => [bar.label, bar.seconds])).toEqual([['Nov 2026', 180]]);
  });
});

describe('waitsByHourOfDay', () => {
  it('adds up the same hour of different days', () => {
    const bars = waitsByHourOfDay([waits(3, 10, 2, 600), waits(5, 10, 1, 60), waits(5, 23, 1, 30)]);

    expect(bars).toHaveLength(24);
    expect(bars[10]).toMatchObject({ label: '10:00', sessions: 3, seconds: 660 });
    expect(bars[23]).toMatchObject({ sessions: 1, seconds: 30 });
    expect(bars[11]).toMatchObject({ sessions: 0, seconds: 0 });
  });
});

describe('formatWait', () => {
  it.each([
    [42, '42s'],
    [18 * 60, '18 min'],
    [65 * 60, '1h 5m'],
    [3599, '1h 0m'],
    [1234 * 3600, '1,234h'],
  ])('reads %i seconds as %s', (seconds, text) => {
    expect(formatWait(seconds)).toBe(text);
  });
});
