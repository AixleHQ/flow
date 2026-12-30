import dayjs from 'dayjs';
import isoWeek from 'dayjs/plugin/isoWeek';

import type { PeriodWindow } from 'shared/analytics/chartHelpers';
import type { AddWorkers } from 'shared/ui/AddWorkersPrompt';

dayjs.extend(isoWeek);

export type Bucket = 'day' | 'week' | 'month';

/** The sessions that joined the queue in one hour, `at` its start. */
export interface HourWaits {
  at: string;
  sessions: number;
  seconds: number;
}

export interface WorkerWaits {
  sessions: number;
  seconds: number;
  medianSeconds: number;
  p95Seconds: number;
  bucket: Bucket;
  projects: { projectId: number; projectName: string; sessions: number; seconds: number; p95Seconds: number }[];
  /** Only the hours in which something began to wait. */
  hours: HourWaits[];
  addWorkers: AddWorkers | null;
}

export interface WaitBar {
  key: string;
  label: string;
  sessions: number;
  seconds: number;
}

const START_OF = { day: 'day', week: 'isoWeek', month: 'month' } as const;
const LABEL = { day: 'MMM D', week: 'MMM D', month: 'MMM YYYY' } as const;

function add(bars: Map<string, WaitBar>, key: string, hour: HourWaits) {
  const bar = bars.get(key);
  if (!bar) return;
  bar.sessions += hour.sessions;
  bar.seconds += hour.seconds;
}

/**
 * One bar per day, week or month of the period in the reader's time zone, the
 * empty ones included. The period is whole UTC days, so its first or last hours
 * can fall on a neighbouring local day, which then gets a bar too.
 */
export function waitsOverTime(hours: HourWaits[], bucket: Bucket, { from, to }: Pick<PeriodWindow, 'from' | 'to'>) {
  const unit = START_OF[bucket];
  const times = [dayjs(from), dayjs(to), ...hours.map((hour) => dayjs(hour.at))].map((time) => time.valueOf());
  const last = dayjs(Math.max(...times));
  const bars = new Map<string, WaitBar>();
  for (let start = dayjs(Math.min(...times)).startOf(unit); !start.isAfter(last); start = start.add(1, bucket)) {
    const key = start.format('YYYY-MM-DD');
    bars.set(key, { key, label: start.format(LABEL[bucket]), sessions: 0, seconds: 0 });
  }
  hours.forEach((hour) => add(bars, dayjs(hour.at).startOf(unit).format('YYYY-MM-DD'), hour));
  return [...bars.values()];
}

const clock = (hour: number) => `${String(hour % 24).padStart(2, '0')}:00`;

export const hourSpan = (hour: number) => `${clock(hour)}–${clock(hour + 1)}`;

/** The 24 hours of the reader's day, each the sum over the whole period. */
export function waitsByHourOfDay(hours: HourWaits[]): WaitBar[] {
  const bars = new Map(
    Array.from({ length: 24 }, (_, hour) => [
      String(hour),
      { key: String(hour), label: clock(hour), sessions: 0, seconds: 0 },
    ]),
  );
  hours.forEach((hour) => add(bars, String(dayjs(hour.at).hour()), hour));
  return [...bars.values()];
}

const whole = new Intl.NumberFormat('en-US', { maximumFractionDigits: 0 });

export function formatWait(seconds: number): string {
  if (seconds < 60) return `${Math.round(seconds)}s`;
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `${minutes} min`;
  if (minutes < 600) return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
  return `${whole.format(minutes / 60)}h`;
}
