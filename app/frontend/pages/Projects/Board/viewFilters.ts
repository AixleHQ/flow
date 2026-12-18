import type { BoardFilters } from './types';

export type ArchivedFilter = 'active' | 'archived' | 'all';

/** A saved view's filters (docs/design/multi-boards.md §6) as the client edits them. Ids are strings. */
export interface ViewFilters {
  search: string;
  assigneeId: string | null;
  assigneeTeamId: string | null;
  epicId: string | null;
  taskType: string | null;
  priority: string | null;
  tags: string[];
  boardIds: string[];
  noBoard: boolean;
  columnIds: string[];
  /** Task field key → condition: a bare value means equal, `{ contains }` matches text. */
  fields: Record<string, unknown>;
  archived: ArchivedFilter;
}

export const EMPTY_VIEW_FILTERS: ViewFilters = {
  search: '',
  assigneeId: null,
  assigneeTeamId: null,
  epicId: null,
  taskType: null,
  priority: null,
  tags: [],
  boardIds: [],
  noBoard: false,
  columnIds: [],
  fields: {},
  archived: 'active',
};

const ARCHIVED: ArchivedFilter[] = ['active', 'archived', 'all'];

export function hasViewFilters(filters: ViewFilters): boolean {
  return Object.keys(savedViewFilters(filters)).length > 0;
}

const numberOrString = (id: string) => (/^\d+$/.test(id) ? Number(id) : id);

/** The filters as a saved view stores them: snake_case keys, empty ones left out. */
export function savedViewFilters(filters: ViewFilters): Record<string, unknown> {
  const saved: Record<string, unknown> = {};
  if (filters.assigneeId) saved.assignee_id = numberOrString(filters.assigneeId);
  if (filters.assigneeTeamId) saved.assignee_team_id = numberOrString(filters.assigneeTeamId);
  if (filters.epicId) saved.epic_id = numberOrString(filters.epicId);
  if (filters.taskType) saved.task_type = filters.taskType;
  if (filters.priority) saved.priority = filters.priority;
  if (filters.search.trim()) saved.search = filters.search.trim();
  if (filters.tags.length > 0) saved.tags = [...filters.tags].sort();
  if (filters.boardIds.length > 0) saved.board_ids = filters.boardIds.map(numberOrString).sort();
  if (filters.noBoard) saved.no_board = true;
  if (filters.columnIds.length > 0) saved.column_ids = filters.columnIds.map(numberOrString).sort();
  const fields = Object.entries(filters.fields).filter(([, condition]) => !isBlankCondition(condition));
  if (fields.length > 0) saved.fields = Object.fromEntries(fields.sort(([a], [b]) => a.localeCompare(b)));
  if (filters.archived !== 'active') saved.archived = filters.archived;
  return saved;
}

function isBlankCondition(condition: unknown): boolean {
  if (condition === null || condition === undefined || condition === '') return true;
  if (typeof condition === 'object' && !Array.isArray(condition)) {
    return Object.values(condition as Record<string, unknown>).every((v) => v === null || v === undefined || v === '');
  }
  return false;
}

export function sameViewFilters(a: ViewFilters, b: ViewFilters): boolean {
  return JSON.stringify(savedViewFilters(a)) === JSON.stringify(savedViewFilters(b));
}

const idOrNull = (value: unknown) => (value === null || value === undefined || value === '' ? null : String(value));

const idList = (value: unknown) => (Array.isArray(value) ? value.map(String) : []);

/** A saved view's filters, stored and sent with the saved-view keys, as the client edits them. */
export function viewFiltersFromSaved(saved: Record<string, unknown>): ViewFilters {
  const { fields, archived, tags, no_board: noBoard } = saved;
  return {
    search: String(saved.search ?? ''),
    assigneeId: idOrNull(saved.assignee_id),
    assigneeTeamId: idOrNull(saved.assignee_team_id),
    epicId: idOrNull(saved.epic_id),
    taskType: idOrNull(saved.task_type),
    priority: idOrNull(saved.priority),
    tags: Array.isArray(tags) ? tags.map(String) : [],
    boardIds: idList(saved.board_ids),
    noBoard: noBoard === true || noBoard === 'true',
    columnIds: idList(saved.column_ids),
    fields:
      fields && typeof fields === 'object' && !Array.isArray(fields) ? { ...(fields as ViewFilters['fields']) } : {},
    archived: ARCHIVED.includes(archived as ArchivedFilter) ? (archived as ArchivedFilter) : 'active',
  };
}

/** On a board, a view applies every filter except the board ones. */
export function withoutBoardFilters(filters: ViewFilters): ViewFilters {
  return { ...filters, boardIds: [], noBoard: false };
}

export function boardFiltersToView(filters: BoardFilters): ViewFilters {
  return {
    ...EMPTY_VIEW_FILTERS,
    search: filters.search,
    assigneeId: filters.assigneeId,
    assigneeTeamId: filters.assigneeTeamId,
    taskType: filters.taskType,
    priority: filters.priority,
    tags: filters.tags,
    archived: filters.showArchived ? 'all' : 'active',
  };
}

export function viewToBoardFilters(filters: ViewFilters): BoardFilters {
  return {
    search: filters.search,
    assigneeId: filters.assigneeId,
    assigneeTeamId: filters.assigneeTeamId,
    taskType: filters.taskType,
    priority: filters.priority,
    tags: filters.tags,
    showArchived: filters.archived !== 'active',
  };
}
