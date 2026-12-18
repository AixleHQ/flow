import { Head, router, usePage } from '@inertiajs/react';
import { ActionIcon, Box, Button, Center, CopyButton, Group, SegmentedControl, TextInput } from '@mantine/core';
import { useDebouncedValue } from '@mantine/hooks';
import {
  IconCloudOff,
  IconColumns,
  IconCopy,
  IconFlag,
  IconLayoutGrid,
  IconLayoutKanban,
  IconListCheck,
  IconRefresh,
  IconSearch,
  IconSearchOff,
  IconStack2,
  IconUser,
  IconX,
} from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';

import type BoardActivity from 'types/generated/BoardActivity';
import type BoardField from 'types/generated/BoardField';
import type BoardMember from 'types/generated/BoardMember';
import type BoardViewPreset from 'types/generated/BoardViewPreset';
import type Project from 'types/generated/Project';
import type TaskAsset from 'types/generated/TaskAsset';
import type TaskComment from 'types/generated/TaskComment';
import type TaskDetail from 'types/generated/TaskDetail';
import type TaskStatistics from 'types/generated/TaskStatistics';
import type TaskWorkflowRun from 'types/generated/TaskWorkflowRun';

import { apiMutate } from 'shared/lib/apiFetch';
import { useInertiaCableStream } from 'shared/lib/hooks/useInertiaCableStream';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { apiV1ProjectTaskPath, companyProjectTasksPath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';

import { assigneeKey, parseAssigneeKey, type BoardTeam } from '../Board/assignee';
import { normalizeTask } from '../Board/normalizeTask';
import { TagFilterCombobox } from '../Board/TagFilterCombobox';
import { TaskDetailSidebar } from '../Board/TaskDetailSidebar';
import type { Column } from '../Board/types';
import { EMPTY_VIEW_FILTERS, hasViewFilters, type ArchivedFilter, type ViewFilters } from '../Board/viewFilters';
import { ViewPresetMenu } from '../Board/ViewPresetMenu';
import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { FieldFilters } from './FieldFilters';
import { FilterPicker, type FilterOption } from './FilterPicker';
import { NOT_ON_ANY_BOARD, taskListParams, type BoardOption, type ListColumn } from './taskList';
import { TasksTable, TasksTableSkeleton, type EpicRef } from './TasksTable';
import { useTaskRows } from './useTaskRows';

// What opening or closing a task reloads: the drawer's own props, and the Column select's
// groups, which lead with the task's first board.
const TASK_DETAIL_PROPS = [
  'selected_task',
  'task_comments',
  'task_assets',
  'task_activities',
  'task_workflow_runs',
  'task_statistics',
  'task_cable_stream',
  'task_journey',
  'columns_by_board',
];

const LIST_PROPS = ['boards', 'project_columns', 'columns', 'columns_by_board', 'epics', 'board_tags', 'board_fields'];

// Mirrors BoardTask::PAGE_SIZE, for a page rendered before the prop existed.
const DEFAULT_PAGE_SIZE = 25;

const NO_BOARD = 'none';

const TYPE_OPTIONS: FilterOption[] = [
  { value: 'epic', label: 'Epic' },
  { value: 'story', label: 'Story' },
  { value: 'bug', label: 'Bug' },
];

const PRIORITY_OPTIONS: FilterOption[] = [
  { value: 'critical', label: 'Critical' },
  { value: 'high', label: 'High' },
  { value: 'medium', label: 'Medium' },
  { value: 'low', label: 'Low' },
];

const ARCHIVED_OPTIONS: Array<{ value: ArchivedFilter; label: string }> = [
  { value: 'active', label: 'Active' },
  { value: 'archived', label: 'Archived' },
  { value: 'all', label: 'All' },
];

const NO_BOARDS: BoardOption[] = [];
const NO_COLUMNS: ListColumn[] = [];
const NO_EPICS: EpicRef[] = [];
const NO_TEAMS: BoardTeam[] = [];
const NO_FIELDS: BoardField[] = [];
const NO_PRESETS: BoardViewPreset[] = [];

interface Props {
  project: Project;
  boards?: BoardOption[];
  projectColumns?: ListColumn[];
  viewPresets?: BoardViewPreset[];
  tasksPageSize?: number;
  cableStream?: string;
  columns: Column[];
  boardFields?: BoardField[];
  boardTags?: string[];
  epics?: EpicRef[];
  members: BoardMember[];
  teams?: BoardTeam[];
  currentUserId?: number;
  taskCableStream?: string | null;
  selectedTask?: TaskDetail | null;
  taskComments?: TaskComment[];
  taskAssets?: TaskAsset[];
  taskActivities?: BoardActivity[];
  taskWorkflowRuns?: TaskWorkflowRun[];
  taskStatistics?: TaskStatistics | null;
  [key: string]: unknown;
}

const single = (value: string | null) => (value ? [value] : []);

function Panel({ children }: { children: ReactNode }) {
  return (
    <Box
      style={{
        border: '1px solid var(--app-border-default)',
        borderRadius: 'var(--mantine-radius-md)',
        backgroundColor: 'var(--app-bg-paper)',
      }}
    >
      {children}
    </Box>
  );
}

const TasksListPage = () => {
  const {
    project,
    boards = NO_BOARDS,
    projectColumns = NO_COLUMNS,
    viewPresets = NO_PRESETS,
    tasksPageSize,
    cableStream,
    columns,
    boardFields = NO_FIELDS,
    boardTags,
    epics = NO_EPICS,
    members,
    teams = NO_TEAMS,
    currentUserId,
    taskCableStream,
    selectedTask: selectedTaskProp,
    taskComments,
    taskAssets,
    taskActivities,
    taskWorkflowRuns,
    taskStatistics,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const tasksUrl = companyProjectTasksPath(project.id);

  const [filters, setFilters] = useState<ViewFilters>(EMPTY_VIEW_FILTERS);
  const update = (change: Partial<ViewFilters>) => setFilters((current) => ({ ...current, ...change }));
  const filtered = hasViewFilters(filters);

  // A typed filter must not send a request per keystroke; a click still applies at once.
  const query = useMemo(() => taskListParams(filters).toString(), [filters]);
  const [debouncedQuery] = useDebouncedValue(query, 300, { leading: true });
  const { status, rows, error, hasMore, loadingMore, loadMore, retry, refresh, replaceRow } = useTaskRows(
    project.id,
    debouncedQuery,
    tasksPageSize ?? DEFAULT_PAGE_SIZE,
  );

  useInertiaCableStream(cableStream, { only: LIST_PROPS, onRefresh: refresh, debounceMs: 1000, maxWaitMs: 3000 });
  useInertiaCableStream(taskCableStream ?? undefined, {
    only: ['selected_task', 'task_comments', 'task_assets', 'task_activities', 'task_workflow_runs', 'task_statistics'],
    enabled: !!selectedTaskProp,
  });

  const selectedTask = useMemo(() => (selectedTaskProp ? normalizeTask(selectedTaskProp) : null), [selectedTaskProp]);
  useEffect(() => {
    if (selectedTask) replaceRow(selectedTask);
  }, [selectedTask, replaceRow]);

  const [pendingTaskNumber, setPendingTaskNumber] = useState<number | null>(null);
  const openTask = useCallback(
    (taskNumber: number) => {
      setPendingTaskNumber(taskNumber);
      router.get(
        tasksUrl,
        { n: taskNumber },
        {
          preserveState: true,
          preserveScroll: true,
          only: TASK_DETAIL_PROPS,
          onFinish: () => setPendingTaskNumber((n) => (n === taskNumber ? null : n)),
        },
      );
    },
    [tasksUrl],
  );
  const closeTask = useCallback(() => {
    setPendingTaskNumber(null);
    router.get(tasksUrl, {}, { preserveState: true, preserveScroll: true, only: TASK_DETAIL_PROPS });
  }, [tasksUrl]);
  const deleteTask = useCallback(
    async (taskId: number) => {
      if (await apiMutate(apiV1ProjectTaskPath(project.id, taskId), { method: 'DELETE' })) {
        closeTask();
        refresh();
      }
    },
    [project.id, closeTask, refresh],
  );
  const taskHref = useCallback((task: { number: number }) => `${tasksUrl}?n=${task.number}`, [tasksUrl]);

  const searchRef = useRef<HTMLInputElement>(null);
  useEffect(() => {
    const handler = (event: KeyboardEvent) => {
      if (event.key !== '/' || event.metaKey || event.ctrlKey || event.altKey) return;
      const target = event.target as HTMLElement | null;
      if (target?.closest('input, textarea, select, [contenteditable="true"]')) return;
      if (document.querySelector('[role="dialog"][aria-modal="true"]')) return;
      event.preventDefault();
      searchRef.current?.focus();
    };
    document.addEventListener('keydown', handler);
    return () => document.removeEventListener('keydown', handler);
  }, []);

  const columnsById = useMemo(() => new Map(projectColumns.map((column) => [column.id, column])), [projectColumns]);
  const epicsById = useMemo(() => new Map(epics.map((epic) => [epic.id, epic])), [epics]);
  const knownTags = useMemo(() => [...(boardTags ?? [])].sort(), [boardTags]);

  const boardOptions: FilterOption[] = [
    ...boards.map((board) => ({ value: String(board.id), label: board.name })),
    { value: NO_BOARD, label: NOT_ON_ANY_BOARD },
  ];
  const columnOptions: FilterOption[] = projectColumns.map((column) => ({
    value: String(column.id),
    label: column.name,
  }));
  const epicOptions: FilterOption[] = epics.map((epic) => ({
    value: String(epic.id),
    label: `#${epic.number} ${epic.title}`,
  }));
  const assigneeOptions: FilterOption[] = [
    ...members.map((m) => ({
      value: assigneeKey({ kind: 'user', id: m.id }) as string,
      label: m.name,
      group: teams.length > 0 ? 'People' : undefined,
    })),
    ...teams.map((t) => ({ value: assigneeKey({ kind: 'team', id: t.id }) as string, label: t.name, group: 'Teams' })),
  ];
  const selectedAssignee = filters.assigneeTeamId
    ? `team:${filters.assigneeTeamId}`
    : filters.assigneeId
      ? `user:${filters.assigneeId}`
      : null;

  const clearFilters = () => setFilters(EMPTY_VIEW_FILTERS);

  let body: ReactNode;
  if (status === 'loading') {
    body = <TasksTableSkeleton />;
  } else if (status === 'error') {
    body = (
      <Panel>
        <EmptyState
          icon={<IconCloudOff size={22} />}
          title="Couldn't load tasks."
          action={
            <Group gap="xs">
              <Button variant="default" size="xs" leftSection={<IconRefresh size={14} />} onClick={retry}>
                Try again
              </Button>
              {error?.requestId && (
                <CopyButton value={error.requestId}>
                  {({ copied, copy }) => (
                    <Button variant="default" size="xs" leftSection={<IconCopy size={14} />} onClick={copy}>
                      {copied ? 'Copied' : 'Copy error ID'}
                    </Button>
                  )}
                </CopyButton>
              )}
            </Group>
          }
        />
      </Panel>
    );
  } else if (rows.length === 0) {
    body = (
      <Panel>
        {filtered ? (
          <EmptyState
            icon={<IconSearchOff size={22} />}
            title="No tasks match these filters."
            action={
              <Button variant="default" size="xs" onClick={clearFilters}>
                Clear filters
              </Button>
            }
          />
        ) : (
          <EmptyState icon={<IconListCheck size={22} />} title="No tasks in this project yet." />
        )}
      </Panel>
    );
  } else {
    body = (
      <>
        <TasksTable rows={rows} columnsById={columnsById} epicsById={epicsById} taskHref={taskHref} onOpen={openTask} />
        {hasMore && (
          <Center py="sm">
            <Button variant="default" size="xs" loading={loadingMore} onClick={loadMore}>
              Load more
            </Button>
          </Center>
        )}
      </>
    );
  }

  return (
    <>
      <Head title={`Tasks — ${project.name}`} />
      <Box>
        <PageHeader
          title="Tasks"
          subtitle="Every task in the project, whatever board its column is on. Open one to see it in full; saved views here are the board's presets too."
          mb={16}
        />

        <Group gap={6} mb="sm" wrap="wrap" align="center">
          <TextInput
            ref={searchRef}
            placeholder="Search title or #N"
            aria-label="Search title or #N"
            leftSection={<IconSearch size={12} />}
            value={filters.search}
            onChange={(e) => {
              const search = e.currentTarget.value;
              setFilters((current) => ({ ...current, search }));
            }}
            size="xs"
            w={{ base: '100%', xs: 200 }}
          />

          <ViewPresetMenu
            projectId={project.id}
            viewPresets={viewPresets}
            currentUserId={currentUserId ?? 0}
            canSave={canExecute}
            viewFilters={filters}
            onApplyViewFilters={setFilters}
          />

          <FilterPicker
            label="Board"
            icon={<IconLayoutKanban size={12} />}
            multiple
            options={boardOptions}
            selected={[...filters.boardIds, ...(filters.noBoard ? [NO_BOARD] : [])]}
            onChange={(picked) =>
              update({ boardIds: picked.filter((v) => v !== NO_BOARD), noBoard: picked.includes(NO_BOARD) })
            }
          />
          <FilterPicker
            label="Column"
            icon={<IconColumns size={12} />}
            multiple
            options={columnOptions}
            selected={filters.columnIds}
            onChange={(columnIds) => update({ columnIds })}
          />
          <FilterPicker
            label="Type"
            icon={<IconLayoutGrid size={12} />}
            options={TYPE_OPTIONS}
            selected={single(filters.taskType)}
            onChange={([taskType]) => update({ taskType: taskType ?? null })}
          />
          <FilterPicker
            label="Priority"
            icon={<IconFlag size={12} />}
            options={PRIORITY_OPTIONS}
            selected={single(filters.priority)}
            onChange={([priority]) => update({ priority: priority ?? null })}
          />
          {(epicOptions.length > 0 || filters.epicId) && (
            <FilterPicker
              label="Epic"
              icon={<IconStack2 size={12} />}
              options={epicOptions}
              selected={single(filters.epicId)}
              onChange={([epicId]) => update({ epicId: epicId ?? null })}
            />
          )}
          <FilterPicker
            label="Assignee"
            icon={<IconUser size={12} />}
            options={assigneeOptions}
            selected={single(selectedAssignee)}
            onChange={([key]) => {
              const assignee = parseAssigneeKey(key ?? null);
              update({
                assigneeId: assignee?.kind === 'user' ? String(assignee.id) : null,
                assigneeTeamId: assignee?.kind === 'team' ? String(assignee.id) : null,
              });
            }}
          />
          {knownTags.length > 0 && (
            <TagFilterCombobox
              allTags={knownTags}
              selected={filters.tags}
              onToggle={(tag) =>
                update({
                  tags: filters.tags.includes(tag) ? filters.tags.filter((t) => t !== tag) : [...filters.tags, tag],
                })
              }
              onClear={() => update({ tags: [] })}
            />
          )}
          {boardFields.length > 0 && (
            <FieldFilters fields={boardFields} conditions={filters.fields} onChange={(fields) => update({ fields })} />
          )}
          <SegmentedControl
            size="xs"
            aria-label="Archived"
            data={ARCHIVED_OPTIONS}
            value={filters.archived}
            onChange={(archived) => update({ archived: archived as ArchivedFilter })}
          />
          {filtered && (
            <ActionIcon variant="subtle" size="sm" color="gray" aria-label="Clear filters" onClick={clearFilters}>
              <IconX size={12} />
            </ActionIcon>
          )}
        </Group>

        {body}
      </Box>

      <TaskDetailSidebar
        task={selectedTask}
        pendingTaskNumber={pendingTaskNumber}
        allTasks={rows}
        epics={epics}
        knownTags={knownTags}
        onClose={closeTask}
        onDelete={deleteTask}
        onOpenTaskNumber={openTask}
        projectId={project.id}
        columns={columns}
        members={members}
        teams={teams}
        comments={taskComments ?? []}
        activities={taskActivities ?? []}
        taskAssets={taskAssets ?? []}
        workflowRuns={taskWorkflowRuns ?? []}
        stats={taskStatistics ?? null}
        canExecute={canExecute}
        currentUserId={currentUserId ?? 0}
        boardFields={boardFields}
      />
    </>
  );
};

setPageLayout(TasksListPage, persistentProjectLayout);

export default TasksListPage;
