/** "A", "A and B", "A, B and C". */
export const andJoin = (names: string[]) =>
  names.length < 2 ? names.join('') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;

export const tasksStay = (count: number) => (count === 1 ? '1 task stays' : `${count} tasks stay`);

/** Column names are unique in a project after trimming, whatever their case. */
export const sameColumnName = (a: string, b: string) => a.trim().toLowerCase() === b.trim().toLowerCase();

/** The refusal of a name `column` already holds, worded as the server words it (Boards::ColumnNameTaken). */
export const columnNameTaken = (column: { name: string; boards: Array<{ name: string }> }) =>
  column.boards.length === 0
    ? `${column.name} already exists (not on any board). Pick another name.`
    : `${column.name} already exists on ${column.boards.map((b) => b.name).join(', ')}. Pick another name.`;

/** A task number searched as `12` or `#12`, else null. */
export function searchedNumber(search: string): number | null {
  const match = search.trim().match(/^#?(\d+)$/);
  return match ? Number(match[1]) : null;
}
