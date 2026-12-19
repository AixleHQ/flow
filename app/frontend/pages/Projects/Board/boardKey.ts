// Mirrors Boards::Key (app/services/boards/key.rb): the same derivation, the same test vectors.

export const RESERVED_BOARD_KEYS = ['MAP'];

const KEY_FORMAT = /^[A-Z0-9]{2,5}$/;

/**
 * The key a name gives: its first three ASCII letters or digits, upcased, with a digit 2–9
 * appended while that key is taken or reserved. Null when the name gives fewer than two
 * characters or every digit is taken.
 */
export function deriveBoardKey(name: string, taken: string[] = []): string | null {
  const base = (name.toUpperCase().match(/[A-Z0-9]/g) ?? []).slice(0, 3).join('');
  if (base.length < 2) return null;

  const unavailable = new Set([...taken.map((key) => key.toUpperCase()), ...RESERVED_BOARD_KEYS]);
  if (!unavailable.has(base)) return base;

  for (let digit = 2; digit <= 9; digit += 1) {
    const candidate = base.length < 5 ? `${base}${digit}` : `${base.slice(0, 4)}${digit}`;
    if (!unavailable.has(candidate)) return candidate;
  }
  return null;
}

/** What a key field accepts as it is typed: upper-case letters and digits, five at most. */
export const keyInput = (value: string) =>
  value
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '')
    .slice(0, 5);

/** Why `key` cannot be a board's key beside `others`, in the server's words; null when it can. */
export function boardKeyError(key: string, others: Array<{ key: string; name: string }>): string | null {
  if (!KEY_FORMAT.test(key)) return 'Use 2–5 letters or digits.';
  if (RESERVED_BOARD_KEYS.includes(key)) return `${key} is reserved.`;
  const holder = others.find((board) => board.key === key);
  return holder ? `${key} is already used by ${holder.name}.` : null;
}

/** Why `name` cannot be a board's name beside `others`, in the server's words; null when it can. */
export function boardNameError(name: string, others: Array<{ name: string }>): string | null {
  const wanted = name.trim().toLowerCase();
  if (!wanted) return 'Name is required.';
  const taken = others.find((board) => board.name.trim().toLowerCase() === wanted);
  return taken ? `${taken.name} already exists. Pick another name.` : null;
}
