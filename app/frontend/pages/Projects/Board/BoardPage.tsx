import {
  DndContext,
  DragOverlay,
  KeyboardCode,
  KeyboardSensor,
  PointerSensor,
  closestCorners,
  pointerWithin,
  useSensor,
  useSensors,
  type CollisionDetection,
} from '@dnd-kit/core';
import { SortableContext, horizontalListSortingStrategy, sortableKeyboardCoordinates } from '@dnd-kit/sortable';
import { Head, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Box,
  Button,
  Checkbox,
  Drawer,
  Group,
  Menu,
  Select,
  Text,
  TextInput,
  Textarea,
  Tooltip,
} from '@mantine/core';
import { useForm } from '@mantine/form';
import { useDebouncedValue } from '@mantine/hooks';
import { notifications } from '@mantine/notifications';
import {
  IconActivity,
  IconArrowsMaximize,
  IconArrowsMinimize,
  IconAlertCircle,
  IconBolt,
  IconCheck,
  IconCheckbox,
  IconColumns,
  IconFlag,
  IconLayoutGrid,
  IconLayoutKanban,
  IconListDetails,
  IconPlus,
  IconSearch,
  IconSettings,
  IconSitemap,
  IconUser,
  IconUsersGroup,
  IconX,
} from '@tabler/icons-react';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { z } from 'zod';

import type Board from 'types/generated/Board';
import type BoardActivity from 'types/generated/BoardActivity';
import type BoardField from 'types/generated/BoardField';
import type BoardMember from 'types/generated/BoardMember';
import type BoardPreset from 'types/generated/BoardPreset';
import type BoardTask from 'types/generated/BoardTask';
import type BoardViewPreset from 'types/generated/BoardViewPreset';
import type BoardWorkflow from 'types/generated/BoardWorkflow';
import type Project from 'types/generated/Project';
import type TaskAsset from 'types/generated/TaskAsset';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';
import type TaskComment from 'types/generated/TaskComment';
import type TaskDetail from 'types/generated/TaskDetail';
import type TaskStatistics from 'types/generated/TaskStatistics';
import type TaskWorkflowRun from 'types/generated/TaskWorkflowRun';

import { phName } from 'shared/lib/analytics';
import { ApiError, apiMutate, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useLocalStorageSet } from 'shared/lib/hooks/useLocalStorage';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { TOUR_EVENTS } from 'shared/lib/productTour';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import {
  apiV1ProjectTasksPath,
  apiV1ProjectTaskPath,
  triggerWorkflowApiV1ProjectTaskPath,
  apiV1ProjectColumnsPath,
  apiV1ProjectColumnPath,
  apiV1ProjectKeyedBoardPath,
  reorderApiV1ProjectColumnsPath,
  companyProjectBoardByKeyPath,
  companyProjectBoardMapPath,
  companyProjectBoardPath,
} from 'shared/routes';
import { ConfirmDeleteModal } from 'shared/ui/ConfirmDeleteModal';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { ActivityFeedPanel } from './ActivityFeedPanel';
import { AddColumnControl } from './AddColumnControl';
import { assigneeFields, assigneeSelectData, parseAssigneeKey, type BoardTeam } from './assignee';
import { BoardColumn } from './BoardColumn';
import { rememberBoardLeft } from './boardHistory';
import styles from './BoardPage.module.css';
import { BoardPresetPicker } from './BoardPresetPicker';
import { BoardSettingsDialog } from './BoardSettingsDialog';
import { BoardSwitcher } from './BoardSwitcher';
import { andJoin, searchedNumber, tasksStay } from './boardText';
import { CardErrorBoundary } from './CardErrorBoundary';
import type { ColumnPick } from './ColumnCombobox';
import { columnSelectData, groupOfColumn, NOT_ON_ANY_BOARD } from './columnGroups';
import { notifyMovedOffBoard } from './movedOffBoard';
import { NewBoardDialog } from './NewBoardDialog';
import { normalizeTask } from './normalizeTask';
import { SearchFallThrough } from './SearchFallThrough';
import { SelectionBar, type BulkAction, type BulkColumnGroup } from './SelectionBar';
import { TagFilterCombobox } from './TagFilterCombobox';
import { TaskCardUI } from './TaskCardUI';
import { TaskDetailSidebar } from './TaskDetailSidebar';
import { TaskFieldInput } from './TaskFieldInput';
import { TaskFieldLabel } from './TaskFieldRows';
import {
  jsonHeaders,
  type BoardFilters,
  type BoardRef,
  type Column,
  type ColumnGroup,
  type JourneyStep,
  type ProjectColumn,
  type Task,
} from './types';
import { useBoardDnd } from './useBoardDnd';
import { boardFilterParams, useBoardTaskPages } from './useBoardTaskPages';
import { useBulkActions } from './useBulkActions';
import { ViewPresetMenu } from './ViewPresetMenu';

// Props a task-open/close visit needs — everything the sidebar renders, and nothing about
// the board list itself. Passed as Inertia's `only` so opening a card doesn't re-run the
// board/columns/tags/epics/members/workflows/view_presets queries on every click.
const TASK_DETAIL_PROPS = [
  'selected_task',
  'task_comments',
  'task_assets',
  'task_activities',
  'task_workflow_runs',
  'task_statistics',
  'task_cable_stream',
  'task_journey',
];

interface Props {
  project: Project;
  board: Board | null;
  /** Every board of the project, in creation order. */
  boards?: BoardRef[];
  /** Every column of the project, on any board or on none. */
  projectColumns?: ProjectColumn[];
  boardPresets?: BoardPreset[];
  columns: Column[];
  /** Every column of the project grouped by board, this board's first: the Column selects and Bulk move offer them. */
  columnsByBoard?: ColumnGroup[];
  // First page of each column only; the rest arrives through useBoardTaskPages.
  tasks: BoardTask[];
  tasksPageSize?: number;
  // Board-wide filter/picker options, which can no longer be derived from `tasks`.
  boardFields?: BoardField[];
  boardTags?: string[];
  epics?: Array<{ id: number; number: number; title: string }>;
  members: BoardMember[];
  teams?: BoardTeam[];
  workflows: BoardWorkflow[];
  viewPresets?: BoardViewPreset[];
  currentUserId?: number;
  cableStream?: string;
  taskCableStream?: string | null;
  recentActivities?: BoardActivity[];
  selectedTask?: TaskDetail | null;
  taskComments?: TaskComment[];
  taskAssets?: TaskAsset[];
  taskActivities?: BoardActivity[];
  taskWorkflowRuns?: TaskWorkflowRun[];
  taskStatistics?: TaskStatistics | null;
  taskJourney?: JourneyStep[];
  taskBudgetDefaults?: TaskBudgetDefault[];
  [key: string]: unknown;
}

const EMPTY_FILTERS: BoardFilters = {
  assigneeId: null,
  assigneeTeamId: null,
  taskType: null,
  priority: null,
  tags: [],
  search: '',
  showArchived: false,
};

const taskSchema = z.object({
  title: z.string().min(1, 'Title is required'),
  description: z.string().optional(),
  taskType: z.string().optional(),
  priority: z.string().optional(),
  assigneeId: z.string().nullable().optional(),
  parentTaskId: z.string().nullable().optional(),
  boardColumnId: z.string().min(1, 'Column is required'),
  fields: z.record(z.string(), z.union([z.string(), z.number()]).nullable()),
});

type TaskFormValues = z.infer<typeof taskSchema>;

const EMPTY_TASK_FORM: TaskFormValues = {
  title: '',
  description: '',
  taskType: 'not_specified',
  priority: '',
  assigneeId: null,
  parentTaskId: null,
  boardColumnId: '',
  fields: {},
};

// Mirrors BoardTask::PAGE_SIZE. Only used when the prop is missing (a partial reload of a page
// rendered before the prop existed) — the server's value wins.
const DEFAULT_TASKS_PAGE_SIZE = 25;

// dnd-kit's default keys, less Enter among the start keys: see the keyboard sensor.
const CARD_KEYBOARD_CODES = {
  start: [KeyboardCode.Space],
  cancel: [KeyboardCode.Esc],
  end: [KeyboardCode.Space, KeyboardCode.Enter, KeyboardCode.Tab],
};

// Stable fallbacks: useBoardTaskPages keys its work off array identity, so a fresh `[]` per render
// would have it re-derive its state on every render for nothing.
const NO_TASKS: Task[] = [];
const NO_COLUMNS: Column[] = [];
const NO_EPICS: Array<{ id: number; number: number; title: string }> = [];
const NO_TEAMS: BoardTeam[] = [];
const NO_FIELDS: BoardField[] = [];
const NO_BOARDS: BoardRef[] = [];
const NO_PROJECT_COLUMNS: ProjectColumn[] = [];

const BOARD_LAYOUT_PROPS = ['board', 'boards', 'project_columns', 'columns', 'columns_by_board', 'tasks'];

const LINKED_COLUMN_MS = 2000;

interface ColumnDeletion {
  column: Column;
  /** Why the column cannot be deleted; null while it may be. */
  refusal: string | null;
  archivedOnly: boolean;
}

const holdsTasks = (column: Column) =>
  column.tasksCount === 1
    ? `${column.name} has 1 task. Move it to another column, then delete the column.`
    : `${column.name} has ${column.tasksCount} tasks. Move them to another column, then delete it.`;

const refusedForTasks = (error: unknown): error is ApiError =>
  error instanceof ApiError && (error.body as { code?: unknown } | undefined)?.code === 'column_has_tasks';

const deletePrompt = (column: Column) =>
  column.boards.length > 1
    ? `Delete ${column.name}? It disappears from ${andJoin(column.boards.map((b) => b.name))}. This action cannot be undone.`
    : `Delete ${column.name}? This action cannot be undone.`;

const BoardPage = () => {
  const {
    project,
    board,
    boards = NO_BOARDS,
    projectColumns = NO_PROJECT_COLUMNS,
    boardPresets,
    columns,
    columnsByBoard,
    tasks: serverTasks,
    tasksPageSize,
    boardFields = NO_FIELDS,
    boardTags,
    epics,
    members,
    teams = NO_TEAMS,
    workflows,
    viewPresets,
    currentUserId,
    cableStream,
    taskCableStream,
    recentActivities,
    selectedTask: selectedTaskProp,
    taskComments,
    taskAssets: taskAssetsProp,
    taskActivities,
    taskWorkflowRuns,
    taskStatistics,
    taskJourney,
    taskBudgetDefaults,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const multi = boards.length > 1;

  const [filters, setFilters] = useState<BoardFilters>(EMPTY_FILTERS);

  // Typing must not fire a request per keystroke now that search runs server-side.
  const [debouncedSearch] = useDebouncedValue(filters.search, 300);
  const serverFilters = useMemo(() => ({ ...filters, search: debouncedSearch }), [filters, debouncedSearch]);

  // Columns load a page at a time: the props carry the first page of each, this hook fetches the
  // rest as columns are scrolled, and re-queries the board server-side whenever a filter is on
  // (including "Show archived", which is how archived tasks reach the board at all).
  const {
    tasks: localTasks,
    setTasks: setLocalTasks,
    pinMove,
    settleMove,
    counts: columnCounts,
    hasMore: columnHasMore,
    loading: columnLoading,
    loadMore: loadMoreColumn,
    settled: searchSettled,
  } = useBoardTaskPages<Task>({
    projectId: project.id,
    enabled: !!board,
    columns: columns ?? NO_COLUMNS,
    initialTasks: serverTasks ?? NO_TASKS,
    pageSize: tasksPageSize ?? DEFAULT_TASKS_PAGE_SIZE,
    filters: serverFilters,
    normalize: normalizeTask,
  });

  const [localColumns, setLocalColumns] = useState<Column[]>(() => columns ?? []);
  useEffect(() => {
    setLocalColumns(columns ?? []);
  }, [columns]);

  const selectedTask = selectedTaskProp ? normalizeTask(selectedTaskProp) : null;

  // Sync the updated selectedTask into localTasks after partial reloads that only refresh
  // the selected task (e.g. editing fields, triggering a workflow, removing a wait).
  // Without this, task cards in the board columns would show stale data until the next
  // full-tasks reload.
  useEffect(() => {
    if (!selectedTaskProp) return;

    const nextTask = normalizeTask(selectedTaskProp);

    setLocalTasks((prev) => prev.map((t) => (t.id === nextTask.id ? nextTask : t)));
  }, [selectedTaskProp, setLocalTasks]);

  // A one-board project keeps /board in the links it makes.
  const boardUrl =
    board && multi ? companyProjectBoardByKeyPath(project.id, board.key) : companyProjectBoardPath(project.id);

  // Agents change cards in quick bursts, one request per change, and every open board reloads on
  // each: a burst is folded into one reload, and a steady stream still reloads every few seconds.
  useInertiaCableStream(cableStream, {
    only: [
      'tasks',
      'columns',
      'columns_by_board',
      'recent_activities',
      'task_budget_defaults',
      'board',
      'boards',
      'project_columns',
    ],
    enabled: !!board,
    debounceMs: 1000,
    maxWaitMs: 3000,
  });

  useInertiaCableStream(taskCableStream ?? undefined, {
    only: [
      'selected_task',
      'task_comments',
      'task_assets',
      'task_activities',
      'task_workflow_runs',
      'task_statistics',
      'task_journey',
    ],
    enabled: !!selectedTaskProp,
  });

  const [createOpen, setCreateOpen] = useState(false);
  const [activityOpen, setActivityOpen] = useState(false);
  const [loading, setLoading] = useState(false);
  const collapsedColumnsStorageKey = board ? `board:${board.id}:collapsedColumns` : null;
  const [collapsedColumns, setCollapsedColumns] = useLocalStorageSet<number>(collapsedColumnsStorageKey, new Set());
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [newBoardOpen, setNewBoardOpen] = useState(false);
  const [columnDeletion, setColumnDeletion] = useState<ColumnDeletion | null>(null);
  const [linkedColumnId, setLinkedColumnId] = useState<number | null>(null);
  const searchInputRef = useRef<HTMLInputElement>(null);

  // A save of the board's columns moves its version; the next change names the new one.
  const [boardVersion, setBoardVersion] = useState(board?.version ?? 0);
  useEffect(() => {
    if (board) setBoardVersion(board.version);
  }, [board, board?.version]);

  // `?column=<id>` (from the Column map) and `?settings=1` act once and then leave the URL.
  const boardId = board?.id;
  useEffect(() => {
    if (boardId === undefined) return;
    const query = new URLSearchParams(window.location.search);
    if (!query.has('column') && !query.has('settings')) return;
    const columnId = Number(query.get('column'));
    if (columnId) setLinkedColumnId(columnId);
    if (query.get('settings') === '1' && canExecute) setSettingsOpen(true);
    query.delete('column');
    query.delete('settings');
    const rest = query.toString();
    window.history.replaceState(
      window.history.state,
      '',
      `${window.location.pathname}${rest ? `?${rest}` : ''}${window.location.hash}`,
    );
  }, [boardId, canExecute]);

  useEffect(() => {
    if (linkedColumnId === null) return;
    const timer = setTimeout(() => setLinkedColumnId(null), LINKED_COLUMN_MS);
    return () => clearTimeout(timer);
  }, [linkedColumnId]);

  const [selectedIds, setSelectedIds] = useState<Set<number>>(new Set());
  // Explicit bulk-selection mode. Off by default: the board stays click-to-open / drag until the
  // user arms it from the "Bulk" toolbar button, so hovering a dense column never reveals or
  // reflows a checkbox (issue #581).
  const [bulkMode, setBulkMode] = useState(false);

  const toggleSelect = useCallback((id: number, checked: boolean) => {
    setSelectedIds((prev) => {
      const next = new Set(prev);
      if (checked) next.add(id);
      else next.delete(id);
      return next;
    });
  }, []);

  const clearSelection = useCallback(() => setSelectedIds(new Set()), []);

  // Leaving bulk mode always drops the selection — a checkbox left checked under a board that no
  // longer shows checkboxes would be invisible state.
  const exitBulkMode = useCallback(() => {
    setBulkMode(false);
    setSelectedIds(new Set());
  }, []);

  const toggleBulkMode = useCallback(() => {
    setBulkMode((on) => {
      if (on) setSelectedIds(new Set());
      return !on;
    });
  }, []);

  const announceBulkMove = useCallback(
    (taskIds: number[], columnId: number) => {
      if (!multi || !board || !columnsByBoard) return false;
      const group = groupOfColumn(columnsByBoard, columnId);
      if (!group || group.board?.key === board.key) return false;
      const single = taskIds.length === 1 ? localTasks.find((t) => t.id === taskIds[0])?.number : undefined;
      notifyMovedOffBoard({
        projectId: project.id,
        what: single !== undefined ? `#${single}` : `${taskIds.length} ${taskIds.length === 1 ? 'task' : 'tasks'}`,
        taskNumber: single,
        board: group.board,
        columnName: group.columns.find((c) => c.id === columnId)?.name ?? '',
      });
      return true;
    },
    [multi, board, columnsByBoard, localTasks, project.id],
  );

  const {
    execute: executeBulkAction,
    bulkSetPriority,
    bulkAssign,
    bulkAddTag,
  } = useBulkActions({
    projectId: project.id,
    onSuccess: clearSelection,
    announceMove: announceBulkMove,
  });

  const toggleColumn = useCallback((_columnId: number, taskIds: number[], select: boolean) => {
    setSelectedIds((prev) => {
      const next = new Set(prev);
      for (const id of taskIds) {
        if (select) next.add(id);
        else next.delete(id);
      }
      return next;
    });
  }, []);

  // The task number a click just requested but whose props haven't landed yet — drives the sidebar
  // skeleton below. Cleared on the request's own `onFinish`, guarded by number so a stale response
  // for an already-superseded click can't clear a newer one's pending state.
  const [pendingTaskNumber, setPendingTaskNumber] = useState<number | null>(null);

  // Opening by the board-local task number (the `?n=` param), for a task the board may not hold
  // a card for — an epic's child or parent that lives on a page no column has loaded.
  //
  // Scoped to just the selected task's own props: the board list, columns, tags, epics,
  // members, etc. don't move when a card is opened or closed. Without this `only`, every
  // click re-ran the full board query set (issue #563).
  const openTaskByNumber = useCallback(
    (taskNumber: number | null) => {
      setPendingTaskNumber(taskNumber);
      router.get(
        boardUrl,
        { n: taskNumber },
        {
          preserveState: true,
          preserveScroll: true,
          only: TASK_DETAIL_PROPS,
          onFinish: () => setPendingTaskNumber((n) => (n === taskNumber ? null : n)),
        },
      );
    },
    [boardUrl],
  );

  const openTask = useCallback((task: Task | null) => openTaskByNumber(task?.number ?? null), [openTaskByNumber]);

  // URL each task card links to. Kept in sync with openTask so a plain click and
  // "open in new tab" land on the same task detail view.
  const taskHref = useCallback((task: Task) => `${boardUrl}?n=${task.number}`, [boardUrl]);

  const closeTask = useCallback(() => {
    setPendingTaskNumber(null);
    router.get(boardUrl, {}, { preserveState: true, preserveScroll: true, only: TASK_DETAIL_PROPS });
  }, [boardUrl]);

  const pointerSensor = useSensor(PointerSensor, { activationConstraint: { distance: 8 } });
  // Dropping a card into an automated column is how a workflow gets started, so
  // a pointer-only board meant keyboard and screen-reader users could not run
  // one at all. Space picks a card up, arrows move it, Space drops it. Enter is
  // left to the card's link, which opens the card.
  const keyboardSensor = useSensor(KeyboardSensor, {
    coordinateGetter: sortableKeyboardCoordinates,
    keyboardCodes: CARD_KEYBOARD_CODES,
  });
  // Viewers cannot reorder/move tasks: register no sensors so drag never activates.
  const sensors = useSensors(...(canExecute ? [pointerSensor, keyboardSensor] : []));

  const collisionDetection = useCallback<CollisionDetection>((args) => {
    const pw = pointerWithin(args);
    if (pw.length > 0) return pw;
    return closestCorners(args);
  }, []);

  const hasActiveFilters = !!(
    filters.assigneeId ||
    filters.assigneeTeamId ||
    filters.taskType ||
    filters.priority ||
    filters.tags.length > 0 ||
    filters.search
  );

  // Every tag on the board, not only the tags of the loaded pages — otherwise a filter could not
  // reach a tag that only exists further down a column.
  const allTags = useMemo(() => [...(boardTags ?? [])].sort(), [boardTags]);

  // Shared by the toolbar combobox and the tag chips on cards, so both paths add and remove the
  // same filter entry — clicking a tag twice (anywhere) clears it.
  const toggleTagFilter = useCallback((tag: string) => {
    setFilters((f) => ({
      ...f,
      tags: f.tags.includes(tag) ? f.tags.filter((t) => t !== tag) : [...f.tags, tag],
    }));
  }, []);

  const clearTagFilter = useCallback(() => setFilters((f) => ({ ...f, tags: [] })), []);

  // Filtering itself is server-side (see useBoardTaskPages); the loaded tasks only need bucketing.
  const tasksByColumn = useMemo(() => {
    const map: Record<number, Task[]> = {};
    for (const col of columns) map[col.id] = [];
    for (const task of localTasks) {
      if (map[task.boardColumnId]) map[task.boardColumnId].push(task);
    }
    for (const col of columns) map[col.id].sort((a, b) => a.position - b.position);
    return map;
  }, [columns, localTasks]);

  const selectableTaskIds = useMemo(
    () =>
      localColumns
        .filter((col) => !collapsedColumns.has(col.id))
        .flatMap((col) => (tasksByColumn[col.id] ?? []).map((task) => task.id)),
    [localColumns, collapsedColumns, tasksByColumn],
  );
  const selectAll = useCallback(() => setSelectedIds(new Set(selectableTaskIds)), [selectableTaskIds]);

  const selectedArchivedIds = useMemo(
    () => new Set(localTasks.filter((t) => t.archived && selectedIds.has(t.id)).map((t) => t.id)),
    [localTasks, selectedIds],
  );
  const runBulkAction = (action: BulkAction, columnId?: number) => {
    let ids = [...selectedIds];
    if (action === 'archive') ids = ids.filter((id) => !selectedArchivedIds.has(id));
    if (action === 'unarchive') ids = [...selectedArchivedIds];
    return executeBulkAction(action, ids, columnId);
  };

  const form = useForm<TaskFormValues>({
    validate: zodResolver(taskSchema),
    initialValues: EMPTY_TASK_FORM,
  });

  // The form's initial values are its dirty baseline and what reset() restores, so a column
  // preset is written there rather than set as a change: otherwise a drawer opened from a column
  // reads as unsaved before anything is typed.
  const resetCreateForm = useCallback(
    (boardColumnId = '') => {
      form.setInitialValues({ ...EMPTY_TASK_FORM, boardColumnId });
      form.reset();
    },
    [form],
  );

  const closeCreate = useCallback(() => {
    setCreateOpen(false);
    resetCreateForm();
  }, [resetCreateForm]);

  // Epics available as a parent in the create drawer. Nesting is one level deep, so an epic
  // itself never gets a parent — the field is hidden when Type is Epic (see below). The list comes
  // from the board rather than the loaded tasks, which hold only a page per column.
  const epicOptions = useMemo(() => (epics ?? []).map((e) => ({ value: String(e.id), label: e.title })), [epics]);

  const handleCreateTask = useCallback(
    async (values: TaskFormValues) => {
      if (!board) return;
      setLoading(true);
      try {
        const isEpic = (values.taskType || 'not_specified') === 'epic';
        const created = await apiRequest<BoardTask>(apiV1ProjectTasksPath(project.id), {
          method: 'POST',
          headers: jsonHeaders,
          body: JSON.stringify({
            boardTask: {
              title: values.title,
              description: values.description,
              taskType: values.taskType || 'not_specified',
              priority: values.priority || null,
              ...assigneeFields(parseAssigneeKey(values.assigneeId ?? null)),
              parentTaskId: !isEpic && values.parentTaskId ? Number(values.parentTaskId) : null,
              boardColumnId: Number(values.boardColumnId),
              fields: Object.fromEntries(Object.entries(values.fields).filter(([, value]) => value != null)),
            },
          }),
        });
        closeCreate();
        setLocalTasks((prev) => [...prev, normalizeTask(created)]);
        // cable will confirm with authoritative server state
      } catch (error) {
        notifyApiFailure(error, 'The task was not created');
      }
      setLoading(false);
    },
    [board, project.id, closeCreate, setLocalTasks],
  );

  const handleDeleteTask = useCallback(
    async (taskId: number) => {
      if (await apiMutate(apiV1ProjectTaskPath(project.id, taskId), { method: 'DELETE' })) closeTask();
    },
    [project.id, closeTask],
  );

  // Drag-and-drop (task moves + column reorder) lives in useBoardDnd so its behaviour is
  // testable without element geometry, which jsdom cannot provide for dnd-kit's sensors.
  const {
    activeTask,
    hoverColumnId,
    handleDragStart,
    handleDragOver,
    handleDragEnd,
    handleDragCancel,
    moveTask,
    moveTaskToEdge,
  } = useBoardDnd({
    projectId: project.id,
    enabled: !!board,
    boardKey: board?.key,
    tasks: localTasks,
    setTasks: setLocalTasks,
    columns: localColumns,
    setColumns: setLocalColumns,
    pinMove,
    settleMove,
  });

  // The product tour's buttons for the member's first card: fill in a company name, and move the card
  // into the column with the trigger without a drag (keyboard and touch).
  const triggerColumnId = localColumns.find((c) => c.workflowBinding)?.id ?? null;
  useEffect(() => {
    const fillTitle = (event: Event) => {
      const title = (event as CustomEvent<{ title?: string }>).detail?.title;
      if (title) form.setFieldValue('title', title);
    };
    const moveToTrigger = () => {
      if (triggerColumnId === null) return;
      const card = localTasks
        .filter((t) => t.boardColumnId !== triggerColumnId)
        .reduce<Task | null>((newest, t) => (!newest || t.id > newest.id ? t : newest), null);
      if (card) void moveTask(card.id, triggerColumnId);
    };
    window.addEventListener(TOUR_EVENTS.fillTaskTitle, fillTitle);
    window.addEventListener(TOUR_EVENTS.moveCardToTrigger, moveToTrigger);
    return () => {
      window.removeEventListener(TOUR_EVENTS.fillTaskTitle, fillTitle);
      window.removeEventListener(TOUR_EVENTS.moveCardToTrigger, moveToTrigger);
    };
  }, [form, localTasks, moveTask, triggerColumnId]);

  const openCreateForColumn = (columnId: number) => {
    resetCreateForm(String(columnId));
    setCreateOpen(true);
  };

  // The `n` key's handler is registered once; this keeps it on the board's first column as it is now.
  const openCreateOnFirstColumn = useRef(() => {});
  openCreateOnFirstColumn.current = () => {
    resetCreateForm(localColumns[0] ? String(localColumns[0].id) : '');
    setCreateOpen(true);
  };

  const requestCloseCreate = useUnsavedChanges({
    opened: canExecute && createOpen,
    dirty: form.isDirty(),
    saving: loading,
    onClose: closeCreate,
  });

  const handleToggleCollapse = useCallback(
    (colId: number) => {
      setCollapsedColumns((prev) => {
        const next = new Set(prev);
        if (next.has(colId)) next.delete(colId);
        else next.add(colId);
        return next;
      });
    },
    [setCollapsedColumns],
  );

  const handleToggleAll = useCallback(() => {
    // Drive the id list off localColumns — it is the live list (reorders, renames and freshly
    // added columns land there first), so the `columns` prop can lag behind it.
    const allIds = localColumns.map((c) => c.id);
    setCollapsedColumns((prev) => (prev.size === allIds.length ? new Set() : new Set(allIds)));
  }, [localColumns, setCollapsedColumns]);

  // Whether every column is currently collapsed — drives the Collapse all / Expand all toggle
  // and the compact "add column" strip.
  const allColumnsCollapsed = localColumns.length > 0 && localColumns.every((c) => collapsedColumns.has(c.id));

  const handleRetryTask = useCallback(
    async (task: Task) => {
      const retried = await apiMutate(triggerWorkflowApiV1ProjectTaskPath(project.id, task.id), {
        method: 'POST',
        headers: jsonHeaders,
      });
      if (retried) router.reload({ only: ['tasks', 'selected_task', 'task_workflow_runs'] });
    },
    [project.id, jsonHeaders],
  );

  const handleRenameColumn = useCallback(
    async (columnId: number, name: string) => {
      try {
        await apiRequest(apiV1ProjectColumnPath(project.id, columnId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({ boardColumn: { name } }),
        });
      } catch (error) {
        return error instanceof ApiError ? error.message : 'The column was not renamed.';
      }
      router.reload({ only: ['columns', 'project_columns'] });
      return null;
    },
    [project.id],
  );

  // Puts the board's columns in this order; the ones left out leave the board, not the project.
  const placeColumns = useCallback(
    async (columnIds: number[]) => {
      if (!board) return;
      const updated = await apiRequest<Board>(apiV1ProjectKeyedBoardPath(project.id, board.key), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ version: boardVersion, columnIds }),
      });
      setBoardVersion(updated.version);
    },
    [board, project.id, boardVersion],
  );

  const removeFromBoard = async (column: Column) => {
    if (!board) return;
    try {
      await placeColumns(localColumns.filter((c) => c.id !== column.id).map((c) => c.id));
    } catch (error) {
      notifyApiFailure(error, 'The column was not removed');
      return;
    }
    setLocalColumns((prev) => prev.filter((c) => c.id !== column.id));
    const nowhere = column.boards.every((b) => b.key === board.key) && column.tasksCount > 0;
    notifications.show({
      message: nowhere
        ? `Removed ${column.name} from ${board.name}. It is not on any board now; its ${tasksStay(column.tasksCount)} in the project.`
        : `Removed ${column.name} from ${board.name}. It is still in the project.`,
    });
    router.reload({ only: BOARD_LAYOUT_PROPS });
  };

  const switchBoard = (key: string) => {
    if (!board || key === board.key) return;
    rememberBoardLeft(project.id, board.key);
    router.visit(companyProjectBoardByKeyPath(project.id, key));
  };

  const openColumnMap = () => router.visit(companyProjectBoardMapPath(project.id));

  const handleDeleteColumn = (column: Column) =>
    setColumnDeletion({ column, refusal: column.tasksCount > 0 ? holdsTasks(column) : null, archivedOnly: false });

  const deleteColumn = async () => {
    if (!columnDeletion) return;
    const { column } = columnDeletion;
    try {
      await apiRequest(apiV1ProjectColumnPath(project.id, column.id), { method: 'DELETE' });
    } catch (error) {
      // `tasksCount` leaves archived tasks out, so only the server knows a column still holds those.
      if (refusedForTasks(error)) {
        setColumnDeletion({ column, refusal: error.message, archivedOnly: column.tasksCount === 0 });
      } else {
        notifyApiFailure(error, 'The column was not deleted');
      }
      return;
    }
    setColumnDeletion(null);
    router.reload({ only: ['columns', 'tasks'] });
  };

  const handleAddColumn = useCallback(
    async (pick: ColumnPick) => {
      if (!board) return;
      if (pick.kind === 'existing') {
        try {
          await placeColumns([...localColumns.map((c) => c.id), pick.column.id]);
        } catch (error) {
          notifyApiFailure(error, 'The column was not added');
          return;
        }
        router.reload({ only: BOARD_LAYOUT_PROPS });
        return;
      }
      try {
        // Append the created column straight from the response instead of reloading the
        // `columns` prop: a reload fired here is an async Inertia partial reload with no
        // ordering guarantee against another one, so it can race a column-reorder reload
        // fired moments later (e.g. the user immediately drags the new column) and land
        // second, clobbering the persisted reorder with this stale, pre-drag order (#580).
        const created = await apiRequest<Column>(apiV1ProjectColumnsPath(project.id), {
          method: 'POST',
          headers: jsonHeaders,
          body: JSON.stringify({ board: board.key, boardColumn: { name: pick.name } }),
        });
        setLocalColumns((prev) => [...prev, created]);
        router.reload({ only: ['boards', 'project_columns'] });
      } catch (error) {
        notifyApiFailure(error, 'The column was not created');
      }
    },
    [board, project.id, localColumns, placeColumns],
  );

  useEffect(() => {
    const handler = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement)?.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || (e.target as HTMLElement)?.isContentEditable)
        return;
      // An open dialog owns the keyboard even when focus is not in a field: it falls to the body when
      // the button it was on unmounts (the tag editor's "+ Add"), and the rest of a tag typed into a
      // task's edit would otherwise open Create task over it.
      if ((e.key === 'n' || e.key === '/') && document.querySelector('[role="dialog"][aria-modal="true"]')) return;

      if (e.key === 'n' && !e.ctrlKey && !e.metaKey) {
        if (!canExecute) return;
        e.preventDefault();
        openCreateOnFirstColumn.current();
      } else if (e.key === '/' && !e.ctrlKey && !e.metaKey) {
        e.preventDefault();
        searchInputRef.current?.focus();
      } else if (e.key === 'Escape' && bulkMode && !(e.target as HTMLElement)?.closest?.('[role="dialog"]')) {
        // Dialogs, the task drawer included, handle their own Escape and ask before discarding
        // input. Acting on it here too would skip that question, or unmount the bulk Add tag prompt.
        exitBulkMode();
      }
    };
    document.addEventListener('keydown', handler);
    return () => document.removeEventListener('keydown', handler);
  }, [canExecute, bulkMode, exitBulkMode]);

  if (!board) {
    return (
      <>
        <Head title={`Board — ${project.name}`} />
        <BoardPresetPicker projectId={project.id} presets={boardPresets ?? []} />
      </>
    );
  }

  const searchMissed =
    multi &&
    filters.search.trim() !== '' &&
    debouncedSearch === filters.search &&
    searchSettled &&
    localTasks.length === 0;

  // A task off this board opens through `?n=`, which the server redirects to a board that holds its
  // column, or to the task's page.
  const openSearchedTask = async () => {
    const number = searchedNumber(filters.search);
    if (number === null) return;
    if (localTasks.some((t) => t.number === number)) {
      openTaskByNumber(number);
      return;
    }
    const params = new URLSearchParams({ 'q[number_eq]': String(number), archived: 'all', limit: '1', view: 'card' });
    let found: BoardTask | undefined;
    try {
      [found] = await apiRequest<BoardTask[]>(`${apiV1ProjectTasksPath(project.id)}?${params.toString()}`);
    } catch (error) {
      notifyApiFailure(error, 'The task could not be looked up');
      return;
    }
    if (!found) return;
    if (localColumns.some((c) => c.id === found.boardColumnId)) openTaskByNumber(number);
    else router.visit(`${boardUrl}?n=${number}`);
  };

  const bulkColumnGroups: BulkColumnGroup[] | undefined =
    multi && columnsByBoard
      ? columnsByBoard.map((group) => ({
          label: group.board?.name ?? NOT_ON_ANY_BOARD,
          columns: group.columns.map((c) => {
            const triggerMode = c.triggerMode ?? localColumns.find((l) => l.id === c.id)?.workflowBinding?.triggerMode;
            return { id: c.id, name: c.name, workflowBinding: triggerMode ? { triggerMode } : null };
          }),
        }))
      : undefined;

  const boardIsFresh =
    multi &&
    localColumns.length > 0 &&
    !hasActiveFilters &&
    !filters.showArchived &&
    localTasks.length === 0 &&
    localColumns.every((c) => (columnCounts[c.id] ?? c.tasksCount) === 0);

  return (
    <>
      <Head title={`Board — ${project.name}`} />
      <Box className={styles.boardRoot}>
        {/* Page header */}
        <PageHeader
          title={
            multi ? (
              <BoardSwitcher
                boards={boards}
                current={board}
                canCreate={canExecute}
                onPick={switchBoard}
                onOpenMap={openColumnMap}
                onNewBoard={() => setNewBoardOpen(true)}
              />
            ) : (
              'Boards'
            )
          }
          subtitle="Plan manual and agent work side by side — drop a task into an automated column to run its workflow, and track every run's progress, status, and cost right on the card."
          mb={16}
          actions={
            canExecute && (
              <Button size="xs" leftSection={<IconPlus size={14} />} onClick={() => setNewBoardOpen(true)}>
                New board
              </Button>
            )
          }
        />

        {/* Filter toolbar. `wrap` matters: with nowrap, nine controls squeezed
            into 390px and every button label got clipped to an empty pill. */}
        <Group gap={6} mb="sm" wrap="wrap" align="center">
          {/* Search */}
          <TextInput
            ref={searchInputRef}
            placeholder="Search tasks"
            aria-label="Search tasks"
            leftSection={<IconSearch size={12} />}
            value={filters.search}
            onChange={(e) => {
              // Capture before the functional updater — see the Archived toggle below.
              const search = e.currentTarget.value;
              setFilters((f) => ({ ...f, search }));
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter') void openSearchedTask();
            }}
            size="xs"
            w={{ base: '100%', xs: 180 }}
          />

          {/* Presets */}
          <ViewPresetMenu
            projectId={project.id}
            viewPresets={viewPresets ?? []}
            currentUserId={currentUserId ?? 0}
            filters={filters}
            onApplyFilters={setFilters}
          />

          {/* Assignee */}
          <Menu shadow="md" width={180} position="bottom-start">
            <Menu.Target>
              <Button
                variant="default"
                size="xs"
                leftSection={<IconUser size={12} />}
                styles={{
                  root: {
                    fontWeight: 400,
                    color:
                      filters.assigneeId || filters.assigneeTeamId
                        ? 'var(--mantine-color-text)'
                        : 'var(--mantine-color-dimmed)',
                  },
                }}
              >
                Assignee:{' '}
                {filters.assigneeTeamId
                  ? (teams.find((t) => String(t.id) === filters.assigneeTeamId)?.name ?? 'Unknown')
                  : filters.assigneeId
                    ? (members.find((m) => String(m.id) === filters.assigneeId)?.name ?? 'Unknown')
                    : 'All'}
              </Button>
            </Menu.Target>
            <Menu.Dropdown>
              <Menu.Item onClick={() => setFilters((f) => ({ ...f, assigneeId: null, assigneeTeamId: null }))}>
                All
              </Menu.Item>
              {members.map((m) => (
                <Menu.Item
                  key={m.id}
                  onClick={() => setFilters((f) => ({ ...f, assigneeId: String(m.id), assigneeTeamId: null }))}
                  fw={filters.assigneeId === String(m.id) ? 600 : 400}
                >
                  {m.name}
                </Menu.Item>
              ))}
              {teams.length > 0 && (
                <>
                  <Menu.Divider />
                  <Menu.Label>Teams</Menu.Label>
                  {teams.map((t) => (
                    <Menu.Item
                      key={`team-${t.id}`}
                      leftSection={<IconUsersGroup size={12} />}
                      onClick={() => setFilters((f) => ({ ...f, assigneeId: null, assigneeTeamId: String(t.id) }))}
                      fw={filters.assigneeTeamId === String(t.id) ? 600 : 400}
                    >
                      {t.name}
                    </Menu.Item>
                  ))}
                </>
              )}
            </Menu.Dropdown>
          </Menu>

          {/* Type */}
          <Menu shadow="md" width={160} position="bottom-start">
            <Menu.Target>
              <Button
                variant="default"
                size="xs"
                leftSection={<IconLayoutGrid size={12} />}
                styles={{
                  root: {
                    fontWeight: 400,
                    color: filters.taskType ? 'var(--mantine-color-text)' : 'var(--mantine-color-dimmed)',
                  },
                }}
              >
                Type: {filters.taskType ? filters.taskType.charAt(0).toUpperCase() + filters.taskType.slice(1) : 'All'}
              </Button>
            </Menu.Target>
            <Menu.Dropdown>
              {[
                { value: null, label: 'All' },
                { value: 'epic', label: 'Epic' },
                { value: 'story', label: 'Story' },
                { value: 'bug', label: 'Bug' },
              ].map(({ value, label }) => (
                <Menu.Item
                  key={label}
                  onClick={() => setFilters((f) => ({ ...f, taskType: value }))}
                  fw={filters.taskType === value ? 600 : 400}
                >
                  {label}
                </Menu.Item>
              ))}
            </Menu.Dropdown>
          </Menu>

          {/* Priority */}
          <Menu shadow="md" width={160} position="bottom-start">
            <Menu.Target>
              <Button
                variant="default"
                size="xs"
                leftSection={<IconFlag size={12} />}
                styles={{
                  root: {
                    fontWeight: 400,
                    color: filters.priority ? 'var(--mantine-color-text)' : 'var(--mantine-color-dimmed)',
                  },
                }}
              >
                Priority:{' '}
                {filters.priority ? filters.priority.charAt(0).toUpperCase() + filters.priority.slice(1) : 'All'}
              </Button>
            </Menu.Target>
            <Menu.Dropdown>
              {[
                { value: null, label: 'All' },
                { value: 'critical', label: 'Critical' },
                { value: 'high', label: 'High' },
                { value: 'medium', label: 'Medium' },
                { value: 'low', label: 'Low' },
              ].map(({ value, label }) => (
                <Menu.Item
                  key={label}
                  onClick={() => setFilters((f) => ({ ...f, priority: value }))}
                  fw={filters.priority === value ? 600 : 400}
                >
                  {label}
                </Menu.Item>
              ))}
            </Menu.Dropdown>
          </Menu>

          {/* Tags — only when there are tags */}
          {allTags.length > 0 && (
            <TagFilterCombobox
              allTags={allTags}
              selected={filters.tags}
              onToggle={toggleTagFilter}
              onClear={clearTagFilter}
            />
          )}

          {/* Show archived toggle */}
          <Checkbox
            label="Archived"
            size="xs"
            checked={filters.showArchived}
            onChange={(e) => {
              // Read the event synchronously — the functional updater below runs
              // after React has recycled the synthetic event, so reading
              // e.currentTarget inside it would throw on a null target.
              const checked = e.currentTarget.checked;
              setFilters((f) => ({ ...f, showArchived: checked }));
            }}
          />

          {/* Clear active filters */}
          {(hasActiveFilters || filters.showArchived) && (
            <ActionIcon
              variant="subtle"
              size="sm"
              color="gray"
              aria-label="Clear filters"
              onClick={() => setFilters(EMPTY_FILTERS)}
            >
              <IconX size={12} />
            </ActionIcon>
          )}

          {/* One unit, so a full row wraps the whole cluster and never strands the gear alone. */}
          <Group gap={6} wrap="nowrap" ml="auto">
            {/* Bulk — arms explicit selection mode. Hidden for view-only members, who get no
                selection affordance at all (issue #581). */}
            {canExecute && (
              <Button
                variant="default"
                size="xs"
                leftSection={bulkMode ? <IconCheck size={12} /> : <IconCheckbox size={12} />}
                onClick={toggleBulkMode}
                styles={
                  bulkMode
                    ? {
                        root: {
                          backgroundColor: 'var(--mantine-color-brand-light)',
                          color: 'var(--mantine-color-brand-6)',
                          borderColor: 'var(--mantine-color-brand-light-hover)',
                        },
                      }
                    : undefined
                }
              >
                {bulkMode ? 'Done' : 'Bulk'}
              </Button>
            )}

            {/* Collapse all */}
            <Button
              variant="default"
              size="xs"
              leftSection={allColumnsCollapsed ? <IconArrowsMaximize size={12} /> : <IconArrowsMinimize size={12} />}
              onClick={handleToggleAll}
            >
              {allColumnsCollapsed ? 'Expand all' : 'Collapse all'}
            </Button>

            {/* Activity */}
            <Button
              variant="default"
              size="xs"
              leftSection={<IconActivity size={12} />}
              onClick={() => setActivityOpen(true)}
            >
              Activity
            </Button>

            <Tooltip label="Column map">
              <ActionIcon variant="subtle" size="sm" aria-label="Column map" onClick={openColumnMap}>
                <IconSitemap size={16} />
              </ActionIcon>
            </Tooltip>

            {canExecute && (
              <Tooltip label="Board settings">
                <ActionIcon
                  variant="subtle"
                  size="sm"
                  aria-label="Board settings"
                  onClick={() => setSettingsOpen(true)}
                >
                  <IconSettings size={16} />
                </ActionIcon>
              </Tooltip>
            )}
          </Group>
        </Group>

        {/* Selection toolbar — second row, visible only when tasks are selected */}
        <SelectionBar
          active={bulkMode}
          selectedCount={selectedIds.size}
          selectedIds={selectedIds}
          archivedCount={selectedArchivedIds.size}
          selectableCount={selectableTaskIds.length}
          onSelectAll={selectAll}
          columns={localColumns}
          columnGroups={bulkColumnGroups}
          members={members}
          teams={teams}
          canExecute={canExecute}
          onAction={runBulkAction}
          onBulkPriority={(priority) => bulkSetPriority([...selectedIds], priority)}
          onBulkAssign={(assignee) => bulkAssign([...selectedIds], assignee)}
          onBulkTag={(tag) => bulkAddTag([...selectedIds], tag)}
          onClear={clearSelection}
        />

        {/* Board area */}
        {searchMissed ? (
          <SearchFallThrough
            projectId={project.id}
            board={board}
            search={filters.search}
            query={boardFilterParams(serverFilters).toString()}
            projectColumns={projectColumns}
            onClearSearch={() => setFilters((f) => ({ ...f, search: '' }))}
          />
        ) : localColumns.length === 0 ? (
          <EmptyState
            icon={<IconColumns size={22} />}
            title={canExecute ? 'No columns on this board' : 'No columns on this board yet.'}
            description={canExecute ? 'Add columns from this project or create new ones.' : undefined}
            action={
              canExecute && (
                <AddColumnControl
                  orientation="horizontal"
                  projectColumns={projectColumns}
                  excludeIds={[]}
                  boardName={multi ? board.name : 'New'}
                  onPick={(pick) => void handleAddColumn(pick)}
                />
              )
            }
          />
        ) : (
          <DndContext
            sensors={sensors}
            collisionDetection={collisionDetection}
            onDragStart={handleDragStart}
            onDragOver={handleDragOver}
            onDragEnd={handleDragEnd}
            onDragCancel={handleDragCancel}
          >
            <Box
              className={[styles.boardArea, boardIsFresh && styles.boardAreaShort].filter(Boolean).join(' ')}
              data-tour="board"
            >
              <SortableContext items={localColumns.map((c) => `col-${c.id}`)} strategy={horizontalListSortingStrategy}>
                {/*
                  A collapsed column still renders its tickets as compact draggable chips, so tickets
                  can always be dragged out to another column instead of being trapped there.
                */}
                {localColumns.map((col, idx) => (
                  <BoardColumn
                    key={col.id}
                    column={col}
                    dataTour={col.id === triggerColumnId ? 'board-trigger-column' : undefined}
                    addTaskDataTour={idx === 0 ? 'board-add-task' : undefined}
                    tasks={tasksByColumn[col.id] ?? []}
                    totalCount={columnCounts[col.id] ?? (tasksByColumn[col.id] ?? []).length}
                    hasMore={columnHasMore[col.id] ?? false}
                    loadingMore={columnLoading[col.id] ?? false}
                    onLoadMore={loadMoreColumn}
                    taskHref={taskHref}
                    onAddTask={openCreateForColumn}
                    onTaskClick={openTask}
                    onRetryTask={canExecute ? handleRetryTask : undefined}
                    onTagClick={toggleTagFilter}
                    boardColumns={localColumns}
                    onMoveTaskToEdge={moveTaskToEdge}
                    onMoveTaskToColumn={moveTask}
                    activeTags={filters.tags}
                    collapsed={collapsedColumns.has(col.id)}
                    onToggleCollapse={handleToggleCollapse}
                    onMoveLeft={
                      idx > 0
                        ? () => {
                            const reordered = [...localColumns];
                            [reordered[idx - 1], reordered[idx]] = [reordered[idx], reordered[idx - 1]];
                            setLocalColumns(reordered);
                            // No follow-up reload: the optimistic order above already matches what
                            // gets persisted, and a reload here could race another in-flight one
                            // and clobber it with stale data (#580) — see useBoardDnd's column
                            // reorder for the full explanation.
                            void apiMutate(reorderApiV1ProjectColumnsPath(project.id), {
                              method: 'PATCH',
                              headers: jsonHeaders,
                              body: JSON.stringify({ board: board.key, columnIds: reordered.map((c) => c.id) }),
                            }).then((saved) => {
                              if (!saved) setLocalColumns(localColumns);
                            });
                          }
                        : undefined
                    }
                    onMoveRight={
                      idx < localColumns.length - 1
                        ? () => {
                            const reordered = [...localColumns];
                            [reordered[idx], reordered[idx + 1]] = [reordered[idx + 1], reordered[idx]];
                            setLocalColumns(reordered);
                            void apiMutate(reorderApiV1ProjectColumnsPath(project.id), {
                              method: 'PATCH',
                              headers: jsonHeaders,
                              body: JSON.stringify({ board: board.key, columnIds: reordered.map((c) => c.id) }),
                            }).then((saved) => {
                              if (!saved) setLocalColumns(localColumns);
                            });
                          }
                        : undefined
                    }
                    onDeleteColumn={() => handleDeleteColumn(col)}
                    onRemoveFromBoard={multi && canExecute ? () => void removeFromBoard(col) : undefined}
                    onRenameColumn={handleRenameColumn}
                    isFiltered={hasActiveFilters}
                    isDropTarget={hoverColumnId === col.id}
                    canExecute={canExecute}
                    selectedIds={selectedIds}
                    onToggleSelect={canExecute && bulkMode ? toggleSelect : undefined}
                    onToggleColumn={canExecute && bulkMode ? toggleColumn : undefined}
                    selectionMode={canExecute && bulkMode}
                    currentBoardKey={board.key}
                    highlighted={linkedColumnId === col.id}
                  />
                ))}
              </SortableContext>

              {canExecute && (
                <AddColumnControl
                  orientation="vertical"
                  projectColumns={projectColumns}
                  excludeIds={localColumns.map((c) => c.id)}
                  boardName={multi ? board.name : 'New'}
                  onPick={(pick) => void handleAddColumn(pick)}
                />
              )}
            </Box>
            {boardIsFresh && (
              <EmptyState
                icon={<IconLayoutKanban size={22} />}
                title={`${board.name} is ready`}
                description={`Add a task to ${localColumns[0].name}, or move one here from another board.`}
              />
            )}
            <DragOverlay dropAnimation={{ duration: 200, easing: 'cubic-bezier(0.25, 1, 0.5, 1)' }}>
              {activeTask ? (
                <Box w={280} style={{ transform: 'rotate(2deg)', filter: 'drop-shadow(0 8px 16px rgba(0,0,0,0.3))' }}>
                  <CardErrorBoundary task={activeTask}>
                    <TaskCardUI task={activeTask} isDragOverlay />
                  </CardErrorBoundary>
                </Box>
              ) : null}
            </DragOverlay>
          </DndContext>
        )}

        <ActivityFeedPanel
          projectId={project.id}
          boardKey={board.key}
          initialActivities={recentActivities ?? []}
          opened={activityOpen}
          onClose={() => setActivityOpen(false)}
        />
      </Box>

      <TaskDetailSidebar
        task={selectedTask}
        pendingTaskNumber={pendingTaskNumber}
        allTasks={localTasks}
        epics={epics ?? NO_EPICS}
        knownTags={allTags}
        onClose={closeTask}
        onDelete={handleDeleteTask}
        onOpenTaskNumber={openTaskByNumber}
        projectId={project.id}
        columns={columns}
        members={members}
        teams={teams}
        comments={taskComments ?? []}
        activities={taskActivities ?? []}
        taskAssets={taskAssetsProp ?? []}
        workflowRuns={taskWorkflowRuns ?? []}
        stats={taskStatistics ?? null}
        canExecute={canExecute}
        currentUserId={currentUserId ?? 0}
        boardFields={boardFields}
        boards={boards}
        columnsByBoard={columnsByBoard}
        currentBoardKey={board.key}
        journey={taskJourney}
      />
      <ConfirmDeleteModal
        opened={!!columnDeletion}
        onClose={() => setColumnDeletion(null)}
        title="Delete column"
        itemId={columnDeletion?.column.id ?? null}
        description={columnDeletion?.refusal ?? (columnDeletion ? deletePrompt(columnDeletion.column) : '')}
        onConfirm={deleteColumn}
        blocked={!!columnDeletion?.refusal}
        blockedAction={
          columnDeletion?.archivedOnly && (
            <Button
              variant="default"
              onClick={() => {
                setFilters((f) => ({ ...f, showArchived: true }));
                setColumnDeletion(null);
              }}
            >
              Show archived
            </Button>
          )
        }
      />
      <BoardSettingsDialog
        opened={settingsOpen}
        onClose={() => setSettingsOpen(false)}
        projectId={project.id}
        board={{ id: board.id, key: board.key, name: board.name, version: boardVersion }}
        boards={boards}
        projectColumns={projectColumns}
        columns={columns}
        workflows={workflows}
        budgetDefaults={taskBudgetDefaults}
      />
      {canExecute && (
        <NewBoardDialog
          opened={newBoardOpen}
          onClose={() => setNewBoardOpen(false)}
          projectId={project.id}
          boards={boards}
          currentKey={board.key}
          projectColumns={projectColumns}
        />
      )}

      {/* Create Task Drawer (AC-15) */}
      <Drawer
        opened={canExecute && createOpen}
        onClose={requestCloseCreate}
        position="right"
        size={620}
        withCloseButton
        title={
          <Text fw={600} size="sm" style={{ letterSpacing: '-0.01em' }}>
            Create task
          </Text>
        }
        styles={{
          header: { borderBottom: '1px solid var(--app-border-default)', padding: '12px 16px' },
          body: { padding: 0, display: 'flex', flexDirection: 'column', height: 'calc(100% - 53px)' },
        }}
      >
        <form
          data-tour="create-task-form"
          onSubmit={form.onSubmit(handleCreateTask)}
          style={{ display: 'flex', flexDirection: 'column', flex: 1, overflow: 'hidden' }}
        >
          {/* Scrollable body */}
          <Box style={{ flex: 1, overflowY: 'auto', padding: 20, display: 'flex', flexDirection: 'column', gap: 14 }}>
            {/* Title — large ghost input */}
            <Box>
              <TextInput
                placeholder="Task title"
                required
                {...form.getInputProps('title')}
                styles={{
                  input: {
                    fontSize: 19,
                    fontWeight: 700,
                    letterSpacing: '-0.02em',
                    padding: '2px 8px',
                    marginLeft: -8,
                    background: 'transparent',
                    border: '1px solid transparent',
                    borderRadius: 5,
                    color: 'var(--mantine-color-text)',
                    transition: 'border-color .12s, background .12s',
                  },
                  wrapper: { marginBottom: form.errors.title ? 4 : 0 },
                }}
                variant="unstyled"
              />
              {form.errors.title && (
                <Text size="xs" c="var(--app-danger-fg)" style={{ display: 'flex', alignItems: 'center', gap: 5 }}>
                  <IconAlertCircle size={13} /> {form.errors.title}
                </Text>
              )}
            </Box>

            {/* Description */}
            <Textarea
              placeholder="Add a description…"
              autosize
              minRows={2}
              styles={{
                input: {
                  background: 'transparent',
                  borderColor: 'transparent',
                  padding: '6px 8px',
                  marginLeft: -8,
                  fontSize: 14,
                  lineHeight: 1.6,
                  resize: 'vertical',
                  minHeight: 60,
                  transition: 'border-color .12s, background .12s',
                },
              }}
              variant="unstyled"
              {...form.getInputProps('description')}
            />

            {/* Properties section */}
            <Box>
              <Box
                style={{
                  fontSize: 12,
                  fontWeight: 600,
                  letterSpacing: '0.04em',
                  textTransform: 'uppercase',
                  color: 'var(--mantine-color-dimmed)',
                  display: 'flex',
                  alignItems: 'center',
                  gap: 8,
                  paddingBottom: 10,
                  borderBottom: '1px solid var(--app-border-default)',
                  marginBottom: 14,
                }}
              >
                <IconListDetails size={14} color="var(--app-primary-strong)" />
                Properties
              </Box>

              {/* Props grid */}
              <Box
                style={{
                  display: 'grid',
                  gridTemplateColumns: '92px 1fr',
                  gap: '10px 12px',
                  padding: '4px 0 14px',
                  alignItems: 'center',
                }}
              >
                <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
                  Column
                </Text>
                <Select
                  data={
                    columnsByBoard
                      ? columnSelectData(columnsByBoard, multi)
                      : columns.map((c) => ({ value: String(c.id), label: c.name }))
                  }
                  aria-label="Column"
                  required
                  size="xs"
                  variant="unstyled"
                  styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
                  {...form.getInputProps('boardColumnId')}
                />

                <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
                  Type
                </Text>
                <Select
                  data={[
                    { value: 'not_specified', label: 'Not specified' },
                    { value: 'epic', label: 'Epic' },
                    { value: 'story', label: 'Story' },
                    { value: 'bug', label: 'Bug' },
                  ]}
                  aria-label="Type"
                  size="xs"
                  variant="unstyled"
                  styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
                  {...form.getInputProps('taskType')}
                  onChange={(v) => {
                    form.setFieldValue('taskType', v ?? 'not_specified');
                    // Nesting is one level deep, so an epic can never have a parent epic.
                    if (v === 'epic') form.setFieldValue('parentTaskId', null);
                  }}
                />

                <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
                  Priority
                </Text>
                <Select
                  data={[
                    { value: '', label: 'None' },
                    { value: 'critical', label: 'Critical' },
                    { value: 'high', label: 'High' },
                    { value: 'medium', label: 'Medium' },
                    { value: 'low', label: 'Low' },
                  ]}
                  clearable
                  size="xs"
                  variant="unstyled"
                  styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
                  {...form.getInputProps('priority')}
                />

                <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
                  Assignee
                </Text>
                <Select
                  data={assigneeSelectData(members, teams)}
                  aria-label="Assignee"
                  clearable
                  searchable
                  size="xs"
                  variant="unstyled"
                  styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
                  {...form.getInputProps('assigneeId')}
                />

                {/* Parent epic — a new task can be attached to an epic on creation. Hidden when
                    the new task is itself an epic (one level of nesting only). */}
                {form.values.taskType !== 'epic' && epicOptions.length > 0 && (
                  <>
                    <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
                      Parent Epic
                    </Text>
                    <Select
                      data={epicOptions}
                      aria-label="Parent Epic"
                      placeholder="No epic"
                      clearable
                      searchable
                      size="xs"
                      variant="unstyled"
                      styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
                      {...form.getInputProps('parentTaskId')}
                    />
                  </>
                )}

                {boardFields.map((field) => (
                  <Fragment key={field.id}>
                    <TaskFieldLabel field={field} />
                    <TaskFieldInput
                      field={field}
                      value={form.values.fields[field.key] ?? null}
                      onChange={(value) => form.setFieldValue('fields', { ...form.values.fields, [field.key]: value })}
                      unstyled
                    />
                  </Fragment>
                ))}
              </Box>

              {/* Automation note (AC-17) */}
              {(() => {
                const selColId = form.values.boardColumnId;
                const selCol = selColId ? columns.find((c) => String(c.id) === selColId) : null;
                if (!selCol?.workflowBinding) return null;
                return (
                  <Box
                    style={{
                      display: 'flex',
                      alignItems: 'flex-start',
                      gap: 8,
                      marginTop: 4,
                      padding: '10px 12px',
                      borderLeft: '2px solid var(--app-primary)',
                      background: 'var(--mantine-color-brand-light)',
                      borderRadius: '0 5px 5px 0',
                      fontSize: 12,
                      color: 'var(--mantine-color-dimmed)',
                    }}
                  >
                    <IconBolt size={14} color="var(--app-primary-strong)" style={{ marginTop: 1, flexShrink: 0 }} />
                    <Text size="xs">
                      Placing this in <strong style={{ color: 'var(--mantine-color-text)' }}>{selCol.name}</strong> will
                      run the{' '}
                      <strong style={{ color: 'var(--mantine-color-text)' }}>
                        {selCol.workflowBinding.workflowName ?? 'workflow'}
                      </strong>{' '}
                      workflow on entry.
                    </Text>
                  </Box>
                );
              })()}
            </Box>
          </Box>

          {/* Footer */}
          <Group
            justify="flex-end"
            gap={8}
            style={{
              padding: '12px 20px',
              borderTop: '1px solid var(--app-border-default)',
              background: 'var(--app-bg-elevated)',
              flexShrink: 0,
            }}
          >
            <Button variant="default" size="sm" onClick={requestCloseCreate}>
              Cancel
            </Button>
            <Button {...phName('create_task_submit')} data-ph-unmask type="submit" size="sm" loading={loading}>
              Create task
            </Button>
          </Group>
        </form>
      </Drawer>
    </>
  );
};

setPageLayout(BoardPage, persistentProjectLayout);

export default BoardPage;
