import type BoardColumn from 'types/generated/BoardColumn';
import type BoardTask from 'types/generated/BoardTask';
import type TaskDetail from 'types/generated/TaskDetail';

import type { BudgetInputs } from 'shared/lib/budget';

export type Column = BoardColumn;

export type Gate = BoardTask['pendingGates'][number];

// The board list payload plus the fields only the drawer's detail payload carries: with one page
// per column loaded, the board cannot find an archived parent epic or an epic's children itself.
export type Task = BoardTask &
  Partial<
    Pick<TaskDetail, 'parentTaskTitle' | 'parentTaskNumber' | 'childTasks' | 'trackerIssues' | 'pullRequests' | 'pages'>
  >;

export interface BoardFilters {
  assigneeId: string | null;
  assigneeTeamId: string | null;
  taskType: string | null;
  priority: string | null;
  tags: string[];
  search: string;
  showArchived: boolean;
}

/** A board as the board switcher lists it, in creation order. */
export interface BoardRef {
  key: string;
  name: string;
  tasksCount: number;
}

export interface BoardLabel {
  key: string;
  name: string;
}

/** One of the project's columns, on any board or on none. */
export interface ProjectColumn {
  id: number;
  name: string;
  tasksCount: number;
  boards: BoardLabel[];
}

/** A column row of the Board settings dialog. `id` is null for a column the save creates. */
export interface ColState {
  uid: string;
  id: number | null;
  name: string;
  purpose: string;
  budget: BudgetInputs;
  removed: boolean;
}

// Categorical, so these read from the chart ramp rather than Material hexes;
// priority is a severity scale, so it reads from the status tokens.
export const TASK_TYPE_COLORS: Record<string, string> = {
  epic: 'var(--app-chart-5)',
  story: 'var(--app-chart-2)',
  bug: 'var(--app-danger-fg)',
  not_specified: 'var(--app-text-tertiary)',
};

export const PRIORITY_COLORS: Record<string, string> = {
  critical: 'var(--app-danger-fg)',
  high: 'var(--app-warning-fg)',
  medium: 'var(--app-chart-4)',
  low: 'var(--app-success-fg)',
};

export const jsonHeaders = { 'Content-Type': 'application/json' };
