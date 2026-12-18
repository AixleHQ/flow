import { savedViewFilters, type ViewFilters } from '../Board/viewFilters';

export interface BoardOption {
  id: number;
  key: string;
  name: string;
}

/** One of the project's columns with the boards that hold it, in board order. */
export interface ListColumn {
  id: number;
  name: string;
  boards: BoardOption[];
}

export const NOT_ON_ANY_BOARD = 'Not on any board';

/** "Dev › Code review", "Dev, QA › Ready for QA", "Not on any board › Icebox". */
export function columnLocation(column: ListColumn | undefined): string {
  if (!column) return '—';
  const boards = column.boards.length > 0 ? column.boards.map((board) => board.name).join(', ') : NOT_ON_ANY_BOARD;
  return `${boards} › ${column.name}`;
}

function append(params: URLSearchParams, key: string, value: unknown) {
  if (Array.isArray(value)) {
    for (const item of value) params.append(`${key}[]`, String(item));
  } else if (value && typeof value === 'object') {
    for (const [inner, innerValue] of Object.entries(value)) append(params, `${key}[${inner}]`, innerValue);
  } else if (value !== null && value !== undefined) {
    params.append(key, String(value));
  }
}

/** The tasks API query for a set of view filters: the saved view's own keys. */
export function taskListParams(filters: ViewFilters): URLSearchParams {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(savedViewFilters(filters))) append(params, key, value);
  // A view's tags mean "carries all of these", as on the board.
  if (filters.tags.length > 0) params.set('tags_match', 'all');
  return params;
}
