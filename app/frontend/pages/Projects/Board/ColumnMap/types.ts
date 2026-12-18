export interface MapBoard {
  id: number;
  key: string;
  name: string;
  columnIds: number[];
  tasksCount: number;
}

export type MoveKind = 'workflow' | 'people' | 'automation';

export interface RecentMove {
  number: number;
  title: string;
  actor: string | null;
  at: string;
}

export interface ObservedMove {
  fromColumnId: number;
  toColumnId: number;
  kind: MoveKind;
  workflowId: number | null;
  workflowName: string | null;
  count: number;
  recent: RecentMove[];
}

export interface PlannedMove {
  fromColumnId: number;
  toColumnId: number;
  outcome: 'pass' | 'fail';
  count: number;
}

export interface MovesData {
  days: number;
  observed: ObservedMove[];
  planned: PlannedMove[];
}

export type MoveFilter = 'all' | 'workflows' | 'people';

export type MovesState =
  { status: 'loading'; data: null } | { status: 'error'; data: null } | { status: 'ready'; data: MovesData };
