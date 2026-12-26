import type { DragEndEvent, DragOverEvent, DragStartEvent, Over } from '@dnd-kit/core';
import { arrayMove } from '@dnd-kit/sortable';
import { type Dispatch, type SetStateAction, useCallback, useRef, useState } from 'react';

import { apiMutate } from 'shared/lib/apiFetch';
import { moveApiV1ProjectTaskPath, reorderApiV1ProjectColumnsPath } from 'shared/routes';

import { cancelDragClick } from './cancelDragClick';
import { type Place, placeTask } from './placeTask';
import type { PendingMove } from './useBoardTaskPages';

const jsonHeaders = { 'Content-Type': 'application/json' };

// The board's drag-and-drop lives here rather than inline in BoardPage so the move/reorder
// behaviour can be driven directly in tests: dnd-kit's pointer and keyboard sensors both need
// real element geometry, which jsdom does not provide, so a rendered board can never produce a
// drag. The hook's inputs are the drag events themselves, which a test can build.

// The board card fields the drag logic reads. Callers pass their own richer task/column type;
// it flows straight back out (`activeTask`) so the drag overlay still renders a full card.
export interface DndTask {
  id: number;
  boardColumnId: number;
  position: number;
}

export interface DndColumn {
  id: number;
}

interface UseBoardDndOptions<T extends DndTask, C extends DndColumn> {
  projectId: number;
  /** False until the project has a board — a drop then persists nothing. */
  enabled: boolean;
  /** The board whose columns are reordered. */
  boardKey?: string;
  tasks: T[];
  setTasks: Dispatch<SetStateAction<T[]>>;
  columns: C[];
  setColumns: Dispatch<SetStateAction<C[]>>;
  /** Keeps a dropped card in place against board reloads until the server shows the move. */
  pinMove?: (taskId: number, move: PendingMove) => void;
  settleMove?: (taskId: number, saved: boolean) => void;
}

interface UseBoardDndResult<T extends DndTask> {
  /** The card being dragged, for the drag overlay. */
  activeTask: T | null;
  /** The column the pointer is currently over, for the drop-target outline. */
  hoverColumnId: number | null;
  handleDragStart: (event: DragStartEvent) => void;
  handleDragOver: (event: DragOverEvent) => void;
  handleDragEnd: (event: DragEndEvent) => Promise<void>;
  handleDragCancel: () => void;
  /** Moves a card to the end of a column, as a drop on the column body would. */
  moveTask: (taskId: number, columnId: number) => Promise<void>;
  /** Moves a card to the very start or end of its own column, past cards that are filtered out or not loaded. */
  moveTaskToEdge: (taskId: number, edge: ColumnEdge) => Promise<void>;
}

export type ColumnEdge = 'top' | 'bottom';

// The server numbers a column from 1 and shifts every card at or below the target slot, so 0 comes
// first whichever cards are on screen.
const TOP_POSITION = 0;

/** Where a dropped card goes, or null when the drop moves nothing. */
function dropPlace<T extends DndTask>(over: Over, origTask: T, snapshot: T[]): Place | null {
  let boardColumnId: number;
  let position: number | undefined;

  if (over.data.current?.task) {
    const overTask = over.data.current.task as T;
    boardColumnId = overTask.boardColumnId;
    position = overTask.position;
  } else if (over.data.current?.columnId) {
    boardColumnId = over.data.current.columnId as number;
  } else {
    return null;
  }

  if (boardColumnId === origTask.boardColumnId && (position === undefined || position === origTask.position)) {
    return null;
  }

  return { boardColumnId, position: position ?? endOfColumn(boardColumnId, origTask, snapshot) };
}

// Columns are paginated, so this max is over the pages the client has loaded, not the whole
// column. That is the right answer anyway: a drop onto the column body lands the card after
// the last card the user can see, and TaskService.move shifts the rest of the column down.
function endOfColumn<T extends DndTask>(boardColumnId: number, origTask: T, snapshot: T[]): number {
  const maxInTargetColumn = snapshot
    .filter((t) => t.boardColumnId === boardColumnId && t.id !== origTask.id)
    .reduce((max, t) => Math.max(max, t.position), 0);
  return maxInTargetColumn + 1;
}

export function useBoardDnd<T extends DndTask, C extends DndColumn>({
  projectId,
  enabled,
  boardKey,
  tasks,
  setTasks,
  columns,
  setColumns,
  pinMove,
  settleMove,
}: UseBoardDndOptions<T, C>): UseBoardDndResult<T> {
  const [activeTask, setActiveTask] = useState<T | null>(null);
  const [hoverColumnId, setHoverColumnId] = useState<number | null>(null);

  const preDragSnapshotRef = useRef<T[]>([]);
  const draggedIdRef = useRef<number | null>(null);
  const dragTypeRef = useRef<'task' | 'column' | null>(null);

  // The pre-drag snapshot has to be taken from the *current* task list. It used to be captured
  // through a `useCallback([])` closure, which froze the list at first render: a task created
  // after mount was missing from the snapshot, so `handleDragEnd` found no `origTask` and bailed
  // out before the PATCH — the card moved on screen (optimistic `handleDragOver`) but the move
  // never persisted until a reload rebuilt the closure. A ref keeps the handler identity stable
  // (it is a DndContext prop) while always reading the latest list.
  const tasksRef = useRef<T[]>(tasks);
  tasksRef.current = tasks;

  const handleDragStart = useCallback((event: DragStartEvent) => {
    if (!(event.activatorEvent instanceof KeyboardEvent)) cancelDragClick();
    const data = event.active.data.current;
    if (data?.type === 'column') {
      dragTypeRef.current = 'column';
      draggedIdRef.current = null;
      setActiveTask(null);
    } else {
      dragTypeRef.current = 'task';
      const taskData = data?.task as T | undefined;
      setActiveTask(taskData ?? null);
      draggedIdRef.current = taskData?.id ?? null;
      preDragSnapshotRef.current = tasksRef.current.map((t) => ({ ...t }));
    }
    setHoverColumnId(null);
  }, []);

  // handleDragOver moves the card into each column the pointer crosses, so a drag that ends
  // without a move has to take the card back to where it started.
  const putBack = useCallback(
    (origTask: T) => {
      setTasks((prev) => {
        const current = prev.find((t) => t.id === origTask.id);
        if (!current) return prev;
        if (current.boardColumnId === origTask.boardColumnId && current.position === origTask.position) return prev;
        return prev.map((t) =>
          t.id === origTask.id ? { ...t, boardColumnId: origTask.boardColumnId, position: origTask.position } : t,
        );
      });
    },
    [setTasks],
  );

  const handleDragOver = useCallback(
    (event: DragOverEvent) => {
      if (dragTypeRef.current === 'column') return; // columns handled in dragEnd only

      const { over } = event;
      if (!over) {
        setHoverColumnId(null);
        return;
      }

      let targetColumnId: number | null = null;
      if (over.data.current?.columnId) {
        targetColumnId = over.data.current.columnId as number;
      } else if (over.data.current?.task) {
        const overTask = over.data.current.task as T;
        targetColumnId = overTask.boardColumnId;
      }

      setHoverColumnId(targetColumnId);

      if (targetColumnId == null) return;
      const activeId = draggedIdRef.current;
      if (activeId == null) return;

      setTasks((prev) => {
        const activeItem = prev.find((t) => t.id === activeId);
        if (!activeItem || activeItem.boardColumnId === targetColumnId) return prev;

        const targetTasks = prev.filter((t) => t.boardColumnId === targetColumnId);
        const maxPos = targetTasks.reduce((max, t) => Math.max(max, t.position), -1);

        return prev.map((t) =>
          t.id === activeId ? { ...t, boardColumnId: targetColumnId!, position: maxPos + 1 } : t,
        );
      });
    },
    [setTasks],
  );

  // Moves a card and persists it: the end of a drag, or a move from the card's menu or the product tour.
  const moveTaskTo = useCallback(
    async (origTask: T, snapshot: T[], place: Place) => {
      const { boardColumnId: targetColumnId, position, append } = place;

      pinMove?.(origTask.id, { fromColumnId: origTask.boardColumnId, ...place });
      setTasks((prev) => placeTask(prev, origTask.id, origTask, place));

      const moved = await apiMutate(moveApiV1ProjectTaskPath(projectId, origTask.id), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ columnId: targetColumnId, ...(append ? {} : { position }) }),
      });
      // On success the cable confirms via board.touch → broadcast_refresh_to(board) → only: ['tasks', 'columns', 'recent_activities']
      settleMove?.(origTask.id, !!moved);
      if (!moved) setTasks(snapshot);
    },
    [projectId, setTasks, pinMove, settleMove],
  );

  const moveTask = useCallback(
    async (taskId: number, columnId: number) => {
      if (!enabled) return;
      const snapshot = tasksRef.current.map((t) => ({ ...t }));
      const task = snapshot.find((t) => t.id === taskId);
      if (!task || task.boardColumnId === columnId) return;
      await moveTaskTo(task, snapshot, { boardColumnId: columnId, position: endOfColumn(columnId, task, snapshot) });
    },
    [enabled, moveTaskTo],
  );

  const moveTaskToEdge = useCallback(
    async (taskId: number, edge: ColumnEdge) => {
      if (!enabled) return;
      const snapshot = tasksRef.current.map((t) => ({ ...t }));
      const task = snapshot.find((t) => t.id === taskId);
      if (!task) return;
      const { boardColumnId } = task;
      const place =
        edge === 'top'
          ? { boardColumnId, position: TOP_POSITION }
          : { boardColumnId, position: endOfColumn(boardColumnId, task, snapshot), append: true };
      await moveTaskTo(task, snapshot, place);
    },
    [enabled, moveTaskTo],
  );

  const handleDragEnd = useCallback(
    async (event: DragEndEvent) => {
      setActiveTask(null);
      setHoverColumnId(null);
      const { active, over } = event;

      // ── Column reorder ──────────────────────────────────────────────────────
      if (dragTypeRef.current === 'column') {
        dragTypeRef.current = null;
        if (!over || active.id === over.id) return;

        const oldIdx = columns.findIndex((c) => `col-${c.id}` === active.id);
        const newIdx = columns.findIndex((c) => `col-${c.id}` === over.id);
        if (oldIdx === -1 || newIdx === -1) return;

        const newOrder = arrayMove(columns, oldIdx, newIdx);
        setColumns(newOrder);

        // Persist to the server. The optimistic `newOrder` above already matches what the
        // server will store (it renumbers columns in the exact order sent), so success needs
        // no follow-up reload — a `router.reload` here is an async Inertia partial reload with
        // no ordering guarantee against any other in-flight reload (e.g. one from creating a
        // column moments earlier), so it can land second and clobber this persisted order with
        // stale data (#580). Only revert on failure.
        const saved = await apiMutate(reorderApiV1ProjectColumnsPath(projectId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({ board: boardKey, columnIds: newOrder.map((c) => c.id) }),
        });
        if (!saved) setColumns(columns);
        return;
      }

      // ── Task move ──────────────────────────────────────────────────────────
      dragTypeRef.current = null;
      const origTask = preDragSnapshotRef.current.find((t) => t.id === draggedIdRef.current);
      draggedIdRef.current = null;
      if (!origTask) return;

      const place = over && enabled ? dropPlace(over, origTask, preDragSnapshotRef.current) : null;
      if (!place) {
        putBack(origTask);
        return;
      }
      await moveTaskTo(origTask, preDragSnapshotRef.current, place);
    },
    [enabled, projectId, boardKey, columns, setColumns, putBack, moveTaskTo],
  );

  const handleDragCancel = useCallback(() => {
    setActiveTask(null);
    setHoverColumnId(null);
    dragTypeRef.current = null;
    const origTask = preDragSnapshotRef.current.find((t) => t.id === draggedIdRef.current);
    draggedIdRef.current = null;
    if (origTask) putBack(origTask);
  }, [putBack]);

  return {
    activeTask,
    hoverColumnId,
    handleDragStart,
    handleDragOver,
    handleDragEnd,
    handleDragCancel,
    moveTask,
    moveTaskToEdge,
  };
}
