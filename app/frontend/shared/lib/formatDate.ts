/**
 * Parse a date value from the server (Ruby Time#to_json format or ISO8601)
 * and return a JS Date. Handles Ruby's default "2026-02-28 13:41:06 UTC" format
 * which new Date() cannot parse directly.
 */
export function parseDate(value: string | null | undefined): Date | null {
  if (!value) return null;
  const d = new Date(value);
  if (!isNaN(d.getTime())) return d;

  // Ruby default: "2026-02-28 13:41:06 UTC"
  const withT = value.replace(' ', 'T').replace(' UTC', 'Z');
  const fallback = new Date(withT);
  return isNaN(fallback.getTime()) ? null : fallback;
}

export function formatDateTime(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleString() : '—';
}

export function formatDate(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleDateString() : '—';
}

export function formatTime(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleTimeString() : '—';
}

/** e.g. "Feb 28" — a day this month or next, where the year is noise. */
export function formatMonthDay(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' }) : '—';
}

/** e.g. "Feb 28, 2026" */
export function formatDateMedium(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' }) : '—';
}

/**
 * A calendar day sent as `YYYY-MM-DD`, e.g. "Feb 28, 2026". Parsed, such a string is
 * midnight UTC, which west of Greenwich is still the day before. Always English: it
 * sits inside English sentences, and some locales end a date with a period of their own.
 */
export function formatCalendarDay(value: string | null | undefined): string {
  const d = parseDate(value);
  return d ? d.toLocaleDateString('en-US', { year: 'numeric', month: 'short', day: 'numeric', timeZone: 'UTC' }) : '—';
}

/** e.g. "Feb 28, 2026, 14:20" — the date alone hides an 8-hour token's renewal. */
export function formatDateTimeShort(value: string | null | undefined): string {
  const d = parseDate(value);
  return d
    ? d.toLocaleString(undefined, {
        year: 'numeric',
        month: 'short',
        day: 'numeric',
        hour: '2-digit',
        minute: '2-digit',
      })
    : '—';
}

/**
 * When a token expires, relative to `now`: "in 7 h (14:20)", "in 25 min (14:20)",
 * "expired 14:20". Beyond a day the absolute date and time read better.
 */
export function formatExpiry(value: string | null | undefined, now: Date = new Date()): string {
  const d = parseDate(value);
  if (!d) return '—';

  const time = d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
  const diffMin = Math.round((d.getTime() - now.getTime()) / 60_000);
  if (diffMin <= 0) return `expired ${Math.abs(diffMin) < 24 * 60 ? time : formatDateTimeShort(value)}`;
  if (diffMin < 60) return `in ${diffMin} min (${time})`;
  if (diffMin < 24 * 60) return `in ${Math.round(diffMin / 60)} h (${time})`;
  return formatDateTimeShort(value);
}

// The Agent Runtimes card reads in the UI language, not the browser's: a Russian browser
// otherwise renders "21 окт. 2026 г." inside English copy. The UI is English-only today, so
// these pin 'en-US' rather than passing `undefined`.
const UI_LOCALE = 'en-US';

const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate());

// Current ICU puts a narrow no-break space (U+202F) before "PM"; it breaks matching and copying.
const plainSpaces = (text: string) => text.replace(/\u202f/g, ' ');

export function formatUiDay(value: string | null | undefined, now: Date = new Date()): string {
  const d = parseDate(value);
  if (!d) return '—';
  const sameYear = d.getFullYear() === now.getFullYear();
  return d.toLocaleDateString(UI_LOCALE, { month: 'short', day: 'numeric', ...(sameYear ? {} : { year: 'numeric' }) });
}

export function formatUiDateTime(value: string | null | undefined): string {
  const d = parseDate(value);
  if (!d) return '—';
  const full = d.toLocaleString(UI_LOCALE, {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  });
  return plainSpaces(full);
}

export function formatUiDayTime(value: string | null | undefined, now: Date = new Date()): string {
  const d = parseDate(value);
  if (!d) return '—';
  const time = plainSpaces(d.toLocaleTimeString(UI_LOCALE, { hour: 'numeric', minute: '2-digit' }));
  return `${formatUiDay(value, now)}, ${time}`;
}

export function formatRelativeDay(value: string | null | undefined, now: Date = new Date()): string {
  const d = parseDate(value);
  if (!d) return '—';
  const days = Math.round((startOfDay(now).getTime() - startOfDay(d).getTime()) / 86_400_000);
  if (days <= 0) return 'today';
  if (days === 1) return 'yesterday';
  if (days < 7) return `${days} days ago`;
  return formatUiDay(value, now);
}

export function formatExpiresIn(value: string | null | undefined, now: Date = new Date()): string {
  const d = parseDate(value);
  if (!d) return '—';
  const minutes = Math.round((d.getTime() - now.getTime()) / 60_000);
  if (minutes <= 0) return 'now';
  if (minutes < 60) return `in ${minutes} min`;
  if (minutes < 24 * 60) return `in ${Math.round(minutes / 60)} h`;
  return `on ${formatUiDay(value, now)}`;
}
