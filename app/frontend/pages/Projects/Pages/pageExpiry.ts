import dayjs from 'dayjs';

const DAY = 'YYYY-MM-DD';

export const dayAfter = (days: number): string => dayjs().add(days, 'day').format(DAY);

export const expiryDay = (expiresAt: string | null): string | null => expiresAt && dayjs(expiresAt).format(DAY);

/** What the server takes as `expires_at`: the end of the day where the person is, or "never". */
export const expiryParam = (day: string | null): string => (day ? dayjs(day).endOf('day').toISOString() : 'never');

export const isExpired = (expiresAt: string | null, now: Date = new Date()): boolean =>
  expiresAt !== null && new Date(expiresAt).getTime() <= now.getTime();
