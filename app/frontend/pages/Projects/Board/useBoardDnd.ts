import type { DragEndEvent, DragOverEvent, DragStartEvent } from '@dnd-kit/core';
import { arrayMove } from '@dnd-kit/sortable';
import { type Dispatch, type SetStateAction, useCallback, useRef, useState } from 'react';

import { apiMutate } from 'shared/lib/apiFetch';
import { moveApiV1ProjectTaskPath, reorderApiV1ProjectColumnsPath } from 'shared/routes';

import { cancelDragClick } from './cancelDragClick';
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
}

export function useBoardDnd<T extends DndTask, C extends DndColumn>({
  projectId,
  enabled,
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
    cancelDragClick();
    const data = event.active.data.current;
    if (data?.type === 'column') {
      dragTypeRef.current = 'column';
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
          body: JSON.stringify({ columnIds: newOrder.map((c) => c.id) }),
        });
        if (!saved) setColumns(columns);
        return;
      }

      // ── Task move ──────────────────────────────────────────────────────────
      dragTypeRef.current = null;
      if (!over || !enabled) {
        draggedIdRef.current = null;
        return;
      }

      const origTask = preDragSnapshotRef.current.find((t) => t.id === draggedIdRef.current);
      draggedIdRef.current = null;
      if (!origTask) return;

      let targetColumnId: number;
      let targetPosition: number | undefined;

      if (over.data.current?.task) {
        const overTask = over.data.current.task as T;
        targetColumnId = overTask.boardColumnId;
        targetPosition = overTask.position;
      } else if (over.data.current?.columnId) {
        targetColumnId = over.data.current.columnId as number;
      } else {
        return;
      }

      const sameColumn = targetColumnId === origTask.boardColumnId;
      if (sameColumn && targetPosition === undefined) return;
      if (sameColumn && targetPosition === origTask.position) return;

      // Columns are paginated, so this max is over the pages the client has loaded, not the whole
      // column. That is the right answer anyway: a drop onto the column body lands the card after
      // the last card the user can see, and TaskService.move shifts the rest of the column down.
      const snapshot = preDragSnapshotRef.current;
      const maxInTargetColumn = snapshot
        .filter((t) => t.boardColumnId === targetColumnId && t.id !== origTask.id)
        .reduce((max, t) => Math.max(max, t.position), 0);
      const position = targetPosition ?? maxInTargetColumn + 1;

      pinMove?.(origTask.id, { fromColumnId: origTask.boardColumnId, boardColumnId: targetColumnId, position });
      setTasks((prev) => {
        const next = prev.map((t) => ({ ...t }));
        const dragged = next.find((t) => t.id === origTask.id);
        if (!dragged) return prev;

        // Same shifts as TaskService#place, so the card is on screen where the server will put it
        // and the positions stay in the server's numbering. Inserting before the target instead
        // leaves a card dropped on the one below it where it was until the response arrives.
        for (const t of next) {
          if (t.id === origTask.id || t.boardColumnId !== targetColumnId) continue;
          if (!sameColumn) {
            if (t.position >= position) t.position += 1;
          } else if (origTask.position < position) {
            if (t.position > origTask.position && t.position <= position) t.position -= 1;
          } else if (t.position >= position && t.position < origTask.position) {
            t.position += 1;
          }
        }
        dragged.boardColumnId = targetColumnId;
        dragged.position = position;

        return next;
      });

      const moved = await apiMutate(moveApiV1ProjectTaskPath(projectId, origTask.id), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ columnId: targetColumnId, position }),
      });
      // On success the cable confirms via board.touch → broadcast_refresh_to(board) → only: ['tasks', 'columns', 'recent_activities']
      settleMove?.(origTask.id, !!moved);
      if (!moved) setTasks(preDragSnapshotRef.current);
    },
    [enabled, projectId, columns, setColumns, setTasks, pinMove, settleMove],
  );

  return { activeTask, hoverColumnId, handleDragStart, handleDragOver, handleDragEnd };
}
