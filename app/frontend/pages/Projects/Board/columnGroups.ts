import type { BoardLabel, ColumnGroup } from './types';

export const NOT_ON_ANY_BOARD = 'Not on any board';

type ColumnOption = { value: string; label: string };
type ColumnSelectData = ColumnOption[] | Array<{ group: string; items: ColumnOption[] }>;

const optionOf = (column: { id: number; name: string }): ColumnOption => ({
  value: String(column.id),
  label: column.name,
});

/** The Column select's options: one group per board while the project has several, else one flat list. */
export function columnSelectData(groups: ColumnGroup[], multi: boolean): ColumnSelectData {
  if (!multi) return groups.flatMap((g) => g.columns.map(optionOf));
  return groups.map((g) => ({ group: g.board?.name ?? NOT_ON_ANY_BOARD, items: g.columns.map(optionOf) }));
}

/** The group that lists a column: under the current board when it is there, else under the first board that holds it. */
export function groupOfColumn(groups: ColumnGroup[], columnId: number): ColumnGroup | undefined {
  return groups.find((g) => g.columns.some((c) => c.id === columnId));
}

/** Where a column is: "Dev, QA › Ready for QA", or "Not on any board › Icebox". */
export function columnPlace(boards: BoardLabel[], columnName: string): string {
  const where = boards.length > 0 ? boards.map((b) => b.name).join(', ') : NOT_ON_ANY_BOARD;
  return `${where} › ${columnName}`;
}

/** The boards a column sits on, as text: "Dev, QA", or "Not on any board". */
export function boardNames(boards: BoardLabel[]): string {
  return boards.length > 0 ? boards.map((b) => b.name).join(', ') : NOT_ON_ANY_BOARD;
}
