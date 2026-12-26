import { Link, router } from '@inertiajs/react';
import {
  ActionIcon,
  Badge,
  Box,
  Button,
  CopyButton,
  Drawer,
  Group,
  Loader,
  Modal,
  Paper,
  Select,
  SimpleGrid,
  Skeleton,
  Stack,
  Tabs,
  Text,
  ThemeIcon,
  Tooltip,
  UnstyledButton,
} from '@mantine/core';
import { notifications } from '@mantine/notifications';
import {
  IconAlertCircle,
  IconArchive,
  IconArchiveOff,
  IconArrowsMaximize,
  IconArrowsMinimize,
  IconArrowUpRight,
  IconBolt,
  IconChartBar,
  IconCheck,
  IconCircleCheck,
  IconClock,
  IconCloudUpload,
  IconCoin,
  IconDownload,
  IconEye,
  IconFileTypePdf,
  IconHourglass,
  IconLayoutGrid,
  IconLink,
  IconListDetails,
  IconMessage,
  IconGitPullRequest,
  IconPencil,
  IconPlayerPlay,
  IconSend,
  IconTag,
  IconTicket,
  IconTrash,
  IconWorld,
  IconWorldOff,
  IconWorldWww,
  IconX,
} from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import Markdown from 'react-markdown';
import {
  Bar,
  BarChart,
  CartesianGrid,
  Cell,
  ResponsiveContainer,
  Tooltip as RechartsTooltip,
  XAxis,
  YAxis,
} from 'recharts';
import remarkGfm from 'remark-gfm';

import type BoardActivity from 'types/generated/BoardActivity';
import type BoardField from 'types/generated/BoardField';
import type BoardMember from 'types/generated/BoardMember';
import type TaskAsset from 'types/generated/TaskAsset';
import type TaskComment from 'types/generated/TaskComment';
import type TaskStatistics from 'types/generated/TaskStatistics';
import type TaskWorkflowRun from 'types/generated/TaskWorkflowRun';

import { type MentionCandidate, MentionEditor } from 'shared/components/MentionEditor/MentionEditor';
import { phName } from 'shared/lib/analytics';
import { ApiError, apiMutate, apiRequest } from 'shared/lib/apiFetch';
import { formatDateTime, formatDateTimeShort } from 'shared/lib/formatDate';
import { useLocalStorage } from 'shared/lib/hooks/useLocalStorage';
import { TOUR_EVENTS } from 'shared/lib/productTour';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { AssetPreviewModal } from 'shared/resources/assets/AssetPreviewModal';
import { taskAssetToPreviewItem } from 'shared/resources/assets/previewItem';
import { getPreviewType, isCarouselPreviewable } from 'shared/resources/assets/previewType';
import {
  apiV1ProjectTaskPath,
  apiV1ProjectTaskCommentsPath,
  apiV1ProjectTaskCommentPath,
  apiV1ProjectTaskAssetsPath,
  apiV1ProjectTaskAssetPath,
  shareApiV1ProjectTaskAssetPath,
  apiV1ProjectTaskGatePath,
  moveApiV1ProjectTaskPath,
  archiveApiV1ProjectTaskPath,
  unarchiveApiV1ProjectTaskPath,
  triggerWorkflowApiV1ProjectTaskPath,
  companyProjectPagePath,
  companyProjectTaskPath,
} from 'shared/routes';
import { CHART_SERIES } from 'shared/theme/chartPalette';
import { FileDropZone } from 'shared/ui/FileDropZone';
import { MarkdownLink } from 'shared/ui/MarkdownLink';

import {
  assigneeFields,
  assigneeKey,
  assigneeSelectData,
  parseAssigneeKey,
  taskAssignee,
  type BoardTeam,
} from './assignee';
import { formatCostCents, formatDuration, formatTokens } from './boardFormat';
import styles from './BoardPage.module.css';
import { canEditComment } from './canEditComment';
import { columnSelectData, groupOfColumn } from './columnGroups';
import { CommentMarkdown, CommentQuestions } from './CommentMentions';
import { gateCiStatus, gateDetail, gateLink, gateRoute, gateTooltip, isReviewGate, reviewGatePageId } from './gates';
import { GATE_CHIP_WIDTH, GateStatusChip } from './GateStatusChip';
import { InlineEditActions } from './InlineEditActions';
import { InlineTagsEditor } from './InlineTagsEditor';
import { LatestRunTile } from './LatestRunTile';
import { notifyMovedOffBoard } from './movedOffBoard';
import { TaskActivityEntry } from './TaskActivityEntry';
import { TaskBoardsLine } from './TaskBoardsLine';
import { TaskBudgetSection } from './TaskBudgetSection';
import { TaskDetailSkeleton } from './TaskDetailSkeleton';
import type { TaskFieldValue } from './TaskFieldInput';
import { TaskFieldRows } from './TaskFieldRows';
import { TaskJourney } from './TaskJourney';
import { WORKFLOW_ACTIVE_STATES } from './taskRuns';
import { TaskRunsPanel } from './TaskRunsPanel';
import { TaskToolUsage } from './TaskToolUsage';
import {
  jsonHeaders,
  TASK_TYPE_COLORS,
  type BoardLabel,
  type Column,
  type ColumnGroup,
  type Gate,
  type JourneyStep,
  type Task,
} from './types';

const TRACKER_LABELS: Record<string, string> = {
  azure_devops: 'Azure Boards',
  jira: 'Jira',
  github: 'GitHub',
  linear: 'Linear',
  youtrack: 'YouTrack',
};

const COMMENT_TAG_SUGGESTIONS = ['feedback', 'tech_design', 'code_review', 'qa_report', 'implementation_notes'];
const AUTHOR_TYPES = [
  { value: '', label: 'All' },
  { value: 'human', label: 'Human' },
  { value: 'agent', label: 'Agent' },
  { value: 'system', label: 'System' },
];

// Gate states that still hold the column auto-trigger or still need a person — the only ones worth
// offering a delete button for.
const GATE_UNRESOLVED_STATUSES = new Set(['pending', 'stale']);

const COMMENT_ANCHOR = /^#comment-(\d+)$/;

function groupReplies(comments: TaskComment[]): Map<number, TaskComment[]> {
  const threads = new Map<number, TaskComment[]>();
  for (const c of comments) {
    if (c.parentId !== null) threads.set(c.parentId, [...(threads.get(c.parentId) ?? []), c]);
  }
  for (const replies of threads.values()) replies.sort((a, b) => a.id - b.id);
  return threads;
}

function linkedCommentFromUrl(): number | null {
  const match = COMMENT_ANCHOR.exec(window.location.hash);
  return match ? Number(match[1]) : null;
}

const NO_FIELDS: BoardField[] = [];

const DRAWER_SIZE = 620;
// Expanding must never narrow the drawer — a plain 50vw did, on any screen under 1240px wide.
const DRAWER_SIZE_WIDE = 'clamp(620px, 90vw, 1200px)';

interface TaskDraft {
  title: string;
  description: string;
  taskType: Task['taskType'];
  priority: string | null;
  assigneeKey: string | null;
  parentTaskId: string | null;
  tags: string[];
}

type EditSection = 'title' | 'description';

const SECTION_FIELDS: Record<EditSection, (keyof TaskDraft)[]> = {
  title: ['title'],
  description: ['description'],
};

function draftFromTask(task: Task): TaskDraft {
  return {
    title: task.title,
    description: task.description ?? '',
    taskType: task.taskType,
    priority: task.priority,
    assigneeKey: assigneeKey(taskAssignee(task)),
    parentTaskId: task.parentTaskId ? String(task.parentTaskId) : null,
    tags: task.tags ?? [],
  };
}

/** Only the fields the draft changed, in the shape of the PATCH body. Empty when nothing changed. */
function changedFields(task: Task, draft: TaskDraft): Record<string, unknown> {
  const saved = draftFromTask(task);
  const changes: Record<string, unknown> = {};
  if (draft.title.trim() !== saved.title) changes.title = draft.title.trim();
  if (draft.description !== saved.description) changes.description = draft.description;
  if (draft.taskType !== saved.taskType) changes.taskType = draft.taskType;
  if (draft.priority !== saved.priority) changes.priority = draft.priority;
  if (draft.assigneeKey !== saved.assigneeKey)
    Object.assign(changes, assigneeFields(parseAssigneeKey(draft.assigneeKey)));
  if (draft.parentTaskId !== saved.parentTaskId) changes.parentTaskId = draft.parentTaskId;
  if (draft.tags.join('\n') !== saved.tags.join('\n')) changes.tags = draft.tags;
  return changes;
}

const TASK_TYPE_OPTIONS = [
  { value: 'not_specified', label: 'Not specified' },
  { value: 'epic', label: 'Epic' },
  { value: 'story', label: 'Story' },
  { value: 'bug', label: 'Bug' },
];

const PRIORITY_OPTIONS = [
  { value: '', label: 'None' },
  { value: 'critical', label: 'Critical' },
  { value: 'high', label: 'High' },
  { value: 'medium', label: 'Medium' },
  { value: 'low', label: 'Low' },
];

function fitToContent(textarea: HTMLTextAreaElement | null) {
  if (!textarea) return;
  textarea.style.height = 'auto';
  textarea.style.height = `${textarea.scrollHeight + textarea.offsetHeight - textarea.clientHeight}px`;
}

const CHART_COLORS = CHART_SERIES;
const CHART_TOOLTIP_STYLE: React.CSSProperties = {
  backgroundColor: 'var(--app-bg-default)',
  border: '1px solid rgba(255,255,255,0.12)',
  borderRadius: 8,
  fontSize: 12,
  color: 'var(--app-text-primary)',
};

async function addTaskComment(
  projectId: number,
  taskId: number,
  body: string,
  tags: string[] = [],
  parentId: number | null = null,
) {
  const saved = await apiMutate(apiV1ProjectTaskCommentsPath(projectId, taskId), {
    method: 'POST',
    headers: jsonHeaders,
    body: JSON.stringify({ taskComment: { body, tags, parentId } }),
  });
  if (saved) router.reload({ only: ['task_comments', 'task_activities'] });
  return saved;
}

async function editTaskComment(projectId: number, taskId: number, commentId: number, body: string) {
  const saved = await apiMutate(apiV1ProjectTaskCommentPath(projectId, taskId, commentId), {
    method: 'PATCH',
    headers: jsonHeaders,
    body: JSON.stringify({ taskComment: { body } }),
  });
  if (saved) router.reload({ only: ['task_comments', 'task_activities'] });
  return saved;
}

async function deleteTaskComment(projectId: number, taskId: number, commentId: number) {
  const deleted = await apiMutate(apiV1ProjectTaskCommentPath(projectId, taskId, commentId), {
    method: 'DELETE',
  });
  if (deleted) router.reload({ only: ['task_comments', 'task_activities'] });
  return deleted;
}

const ASSET_UPLOAD_CONCURRENCY = 3;
const LISTED_UPLOAD_FAILURES = 5;

/** Resolves with why the file was refused, or null once it is attached. */
async function postTaskAsset(projectId: number, taskId: number, file: File): Promise<string | null> {
  const formData = new FormData();
  formData.append('task_asset[name]', file.name);
  formData.append('task_asset[file]', file);
  try {
    await apiRequest(apiV1ProjectTaskAssetsPath(projectId, taskId), { method: 'POST', body: formData });
    return null;
  } catch (error) {
    return error instanceof ApiError ? error.message : 'The upload failed';
  }
}

async function uploadTaskAssets(projectId: number, taskId: number, files: File[], onProgress: (done: number) => void) {
  let next = 0;
  let done = 0;
  const failures: string[] = [];
  const worker = async () => {
    while (next < files.length) {
      const file = files[next++];
      const reason = await postTaskAsset(projectId, taskId, file);
      if (reason) failures.push(`${file.name}: ${reason}`);
      done += 1;
      onProgress(done);
    }
  };
  await Promise.all(Array.from({ length: Math.min(ASSET_UPLOAD_CONCURRENCY, files.length) }, worker));
  if (failures.length > 0) {
    const hidden = failures.length - LISTED_UPLOAD_FAILURES;
    notifications.show({
      color: 'red',
      title: files.length > 1 ? `${failures.length} of ${files.length} files failed to upload` : undefined,
      message: (
        <>
          {failures.slice(0, LISTED_UPLOAD_FAILURES).map((failure, index) => (
            <div key={`${index}:${failure}`}>{failure}</div>
          ))}
          {hidden > 0 && <div>and {hidden} more</div>}
        </>
      ),
    });
  }
  router.reload({ only: ['task_assets', 'task_activities'] });
}

async function deleteTaskAsset(projectId: number, taskId: number, assetId: number) {
  const deleted = await apiMutate(apiV1ProjectTaskAssetPath(projectId, taskId, assetId), {
    method: 'DELETE',
  });
  if (deleted) router.reload({ only: ['task_assets', 'task_activities'] });
}

async function unshareTaskAsset(projectId: number, taskId: number, assetId: number) {
  const unshared = await apiMutate(shareApiV1ProjectTaskAssetPath(projectId, taskId, assetId), {
    method: 'DELETE',
  });
  if (unshared) router.reload({ only: ['task_assets'] });
}

function deleteTaskGate(projectId: number, taskId: number, gateId: number): Promise<boolean> {
  return apiMutate(apiV1ProjectTaskGatePath(projectId, taskId, gateId), { method: 'DELETE' });
}

export function TaskDetailSidebar({
  task,
  pendingTaskNumber,
  allTasks,
  epics,
  knownTags,
  onClose,
  onDelete,
  onOpenTaskNumber,
  projectId,
  columns,
  members,
  teams = [],
  comments,
  activities,
  taskAssets,
  workflowRuns,
  stats,
  canExecute,
  currentUserId,
  boardFields = NO_FIELDS,
  variant = 'drawer',
  boards,
  columnsByBoard,
  currentBoardKey,
  journey,
}: {
  task: Task | null;
  /** A task number whose props are still in flight — draws the skeleton until it resolves. */
  pendingTaskNumber: number | null;
  /** The pages the board holds — a fallback source, not the whole board. */
  allTasks: Task[];
  /** Every epic on the board, for the Parent Epic picker. */
  epics: Array<{ id: number; number: number; title: string }>;
  /** Every tag on the board, offered as autocomplete when tagging this task. */
  knownTags: string[];
  /** Closes the drawer. The page variant has nothing to close. */
  onClose?: () => void;
  onDelete: (taskId: number) => void;
  /** Opens a task by its board number — the board may hold no card for it (an unloaded child or parent). */
  onOpenTaskNumber: (taskNumber: number) => void;
  projectId: number;
  columns: Column[];
  members: BoardMember[];
  teams?: BoardTeam[];
  comments: TaskComment[];
  activities: BoardActivity[];
  taskAssets: TaskAsset[];
  workflowRuns: TaskWorkflowRun[];
  stats: TaskStatistics | null;
  canExecute: boolean;
  /** The signed-in user, so a comment's own-author edit window can be gated client-side. */
  currentUserId: number;
  /** The board's own fields, shown and edited under the built-in properties. */
  boardFields?: BoardField[];
  /** `page` is the task's own page: no drawer chrome, and the properties sit beside the description. */
  variant?: 'drawer' | 'page';
  /** The project's boards. With two or more, the task shows the boards it is on. */
  boards?: BoardLabel[];
  /** Every column of the project grouped by board, for the Column select. Without it the select offers `columns`. */
  columnsByBoard?: ColumnGroup[];
  /** The board the drawer is open over: a move to a column it does not hold says where the task went. */
  currentBoardKey?: string;
  /** The columns the task went through, newest first. Without it there is no Journey tab. */
  journey?: JourneyStep[];
}) {
  const [tab, setTab] = useState<string | null>('details');
  const multi = (boards?.length ?? 0) > 1;
  const [movingTo, setMovingTo] = useState<string | null>(null);
  const [edits, setEdits] = useState<Partial<TaskDraft>>({});
  const [editing, setEditing] = useState<EditSection[]>([]);
  const [savingSection, setSavingSection] = useState<EditSection | null>(null);
  // Only the fields the person changed are kept; the rest follow the task, so a change made
  // elsewhere during the edit (an agent adding a tag) shows in the form and Save does not undo it.
  const draft = task ? { ...draftFromTask(task), ...edits } : null;
  const [savingTask, setSavingTask] = useState(false);
  const [previewKey, setPreviewKey] = useState<string | null>(null);
  const previewItems = useMemo(
    () =>
      (taskAssets ?? [])
        .filter((a) => a.fileUrl && isCarouselPreviewable(getPreviewType(a.contentType, a.name)))
        .map((a) => {
          const authorName =
            a.authorType === 'human'
              ? (members.find((m) => m.id === a.authorId)?.name ?? null)
              : a.authorType.charAt(0).toUpperCase() + a.authorType.slice(1);
          return taskAssetToPreviewItem(a, authorName);
        }),
    [taskAssets, members],
  );
  const previewIndex = previewItems.findIndex((i) => i.key === previewKey);
  const handlePreviewIndexChange = useCallback(
    (next: number) => setPreviewKey(previewItems[next]?.key ?? null),
    [previewItems],
  );
  const closePreview = useCallback(() => setPreviewKey(null), []);
  useEffect(() => {
    window.addEventListener(TOUR_EVENTS.closeAssetPreview, closePreview);
    return () => window.removeEventListener(TOUR_EVENTS.closeAssetPreview, closePreview);
  }, [closePreview]);
  useEffect(() => {
    const openAssets = () => setTab('assets');
    window.addEventListener(TOUR_EVENTS.openAssetsTab, openAssets);
    return () => window.removeEventListener(TOUR_EVENTS.openAssetsTab, openAssets);
  }, []);
  const [pendingTitle, setPendingTitle] = useState<string | null>(null);
  const [pendingDesc, setPendingDesc] = useState<string | null>(null);
  const [deleteConfirm, setDeleteConfirm] = useState(false);
  const [wide, setWide] = useLocalStorage('board:taskDetail:wide', false);
  const [commentBody, setCommentBody] = useState('');
  const mentionCandidates = useMemo<MentionCandidate[]>(
    () => [
      ...members.filter((m) => m.id !== currentUserId).map((m) => ({ kind: 'user' as const, id: m.id, name: m.name })),
      ...teams.map((t) => ({ kind: 'team' as const, id: t.id, name: t.name })),
    ],
    [members, teams, currentUserId],
  );
  const [commentTags, setCommentTags] = useState<string[]>([]);
  const [submittingComment, setSubmittingComment] = useState(false);
  const [editingCommentId, setEditingCommentId] = useState<number | null>(null);
  const [editingCommentBody, setEditingCommentBody] = useState('');
  const [savingCommentEdit, setSavingCommentEdit] = useState(false);
  const [commentToDelete, setCommentToDelete] = useState<number | null>(null);
  // The thread a reply is being written in: the id of the comment that starts it.
  const [replyTo, setReplyTo] = useState<number | null>(null);
  const [replyBody, setReplyBody] = useState('');
  const [submittingReply, setSubmittingReply] = useState(false);
  const [deletingComment, setDeletingComment] = useState(false);
  const [authorFilter, setAuthorFilter] = useState('');
  const [tagFilter, setTagFilter] = useState('');
  const [linkedCommentId, setLinkedCommentId] = useState<number | null>(null);
  const scrolledToCommentId = useRef<number | null>(null);
  const [triggeringWorkflow, setTriggeringWorkflow] = useState(false);
  const [archiving, setArchiving] = useState(false);
  const [deletingGateId, setDeletingGateId] = useState<number | null>(null);

  const [assetUploadTotal, setAssetUploadTotal] = useState(0);
  const [assetUploadDone, setAssetUploadDone] = useState(0);
  const isUploadingAssets = assetUploadTotal > 0;

  // Comment drafts and the card's edit-mode draft are at stake; nothing in edit mode saves before Save.
  const editedComment = comments.find((c) => c.id === editingCommentId);
  const requestClose = useUnsavedChanges({
    opened: !!task,
    dirty:
      commentBody.trim() !== '' ||
      replyBody.trim() !== '' ||
      (editedComment !== undefined && editingCommentBody.trim() !== editedComment.body) ||
      (task != null && draft !== null && Object.keys(changedFields(task, draft)).length > 0),
    saving: submittingComment || submittingReply || savingCommentEdit || savingTask,
    onClose,
  });

  // Clear optimistic overrides when cable brings fresh task data
  useEffect(() => {
    setPendingTitle(null);
    setPendingDesc(null);
  }, [task?.updatedAt]);

  const commentMatches = useCallback(
    (c: TaskComment) => {
      if (authorFilter && c.authorType !== authorFilter) return false;
      if (tagFilter && !(c.tags ?? []).some((t) => t.toLowerCase().includes(tagFilter.toLowerCase()))) return false;
      return true;
    },
    [authorFilter, tagFilter],
  );
  const filteredComments = useMemo(() => comments.filter(commentMatches), [comments, commentMatches]);

  // Threads one level deep, newest first; a thread's replies oldest first, as a conversation reads.
  const repliesByThread = useMemo(() => groupReplies(comments), [comments]);
  const visibleThreads = useMemo(() => {
    const ids = new Set(comments.map((c) => c.id));
    return comments
      .filter((c) => c.parentId === null || !ids.has(c.parentId))
      .map((start) => ({ start, replies: (repliesByThread.get(start.id) ?? []).filter(commentMatches) }))
      .filter(({ start, replies }) => commentMatches(start) || replies.length > 0);
  }, [comments, repliesByThread, commentMatches]);

  // Board-wide epics, from their own prop: the loaded pages hold only some of them.
  const epicTasks = useMemo(() => epics.filter((e) => e.id !== task?.id), [epics, task?.id]);

  // Children come with the task payload. The board-derived list is the fallback for a render that
  // has not received the detail payload yet (a card opened straight from a partial reload).
  const childTasks = useMemo(() => {
    if (task?.childTasks) {
      return task.childTasks.map((c) => ({ id: c.id, number: c.number, title: c.title, taskType: c.taskType }));
    }
    return allTasks
      .filter((t) => t.parentTaskId === task?.id)
      .map((t) => ({ id: t.id, number: t.number, title: t.title, taskType: t.taskType }));
  }, [task?.childTasks, allTasks, task?.id]);

  // The drawer lists the task's whole CI history, not only what is still blocking it: a failed or a
  // stale gate is the most interesting thing on a card, and both have already left `pendingGates`.
  // The fallback keeps the panel working for a payload serialized before `ciGates` existed.
  const gatesForPanel = useMemo<Gate[]>(() => {
    const history = task?.ciGates ?? [];
    return history.length > 0 ? history : (task?.pendingGates ?? []).filter((gate) => !isReviewGate(gate));
  }, [task?.ciGates, task?.pendingGates]);
  const reviewGates = useMemo<Gate[]>(() => (task?.pendingGates ?? []).filter(isReviewGate), [task?.pendingGates]);

  const hasStaleGate = useMemo(() => gatesForPanel.some((gate) => gateCiStatus(gate) === 'stale'), [gatesForPanel]);

  const parentTask = useMemo(
    () => (task?.parentTaskId ? allTasks.find((t) => t.id === task.parentTaskId) : null) ?? null,
    [allTasks, task?.parentTaskId],
  );

  // The board only loads active tasks, so an archived parent epic is absent from `allTasks`.
  // The serialized parentTaskTitle keeps the link visible (and the select's current value
  // selectable) even when the epic itself was never loaded onto the board.
  // The epic may be on a page this board has not loaded; it is still openable by id, and the
  // epics prop names it. Only a task missing from both (an archived epic) has no card to open.
  const parentEpic = useMemo(
    () => (task?.parentTaskId ? epics.find((e) => e.id === task.parentTaskId) : undefined) ?? null,
    [epics, task?.parentTaskId],
  );
  const parentLinkNumber = parentTask?.number ?? parentEpic?.number ?? null;

  const parentTaskTitle = parentTask?.title ?? parentEpic?.title ?? task?.parentTaskTitle ?? null;

  // Options for the Parent Epic select: every epic on the board, plus the current parent when
  // it is not among them — without it Mantine has no option matching `value` and renders blank.
  const parentEpicOptions = useMemo(() => {
    const options = epicTasks.map((e) => ({ value: String(e.id), label: e.title }));
    if (task?.parentTaskId && !options.some((o) => o.value === String(task.parentTaskId))) {
      options.unshift({ value: String(task.parentTaskId), label: parentTaskTitle ?? `#${task.parentTaskNumber}` });
    }
    return options;
  }, [epicTasks, task?.parentTaskId, task?.parentTaskNumber, parentTaskTitle]);

  useEffect(() => {
    if (task) {
      const linked = linkedCommentFromUrl();
      setTab(linked === null ? 'details' : 'comments');
      setLinkedCommentId(linked);
      scrolledToCommentId.current = null;
      setEdits({});
      setEditing([]);
      setDeleteConfirm(false);
      setCommentBody('');
      setCommentTags([]);
      setReplyTo(null);
      setReplyBody('');
      setAuthorFilter('');
      setTagFilter('');
    }
  }, [task?.id]);

  useEffect(() => {
    const followCommentLink = () => {
      const linked = linkedCommentFromUrl();
      if (linked === null) return;
      setTab('comments');
      setAuthorFilter('');
      setTagFilter('');
      setLinkedCommentId(linked);
      scrolledToCommentId.current = null;
    };
    window.addEventListener('hashchange', followCommentLink);
    return () => window.removeEventListener('hashchange', followCommentLink);
  }, []);

  // A ref callback, not an effect: in the drawer the comment mounts a frame after the panel does
  // (the drawer renders through a portal), so only its own mount knows when it can be scrolled to.
  const scrollToLinkedComment = useCallback(
    (node: HTMLElement | null) => {
      if (!node || scrolledToCommentId.current === linkedCommentId) return;
      scrolledToCommentId.current = linkedCommentId;
      node.scrollIntoView({ block: 'center' });
    },
    [linkedCommentId],
  );

  const isEditing = (section: EditSection) => editing.includes(section);

  const startEdit = (section: EditSection) => setEditing((e) => (e.includes(section) ? e : [...e, section]));

  const closeSection = (section: EditSection) => {
    setEditing((e) => e.filter((x) => x !== section));
    setEdits((e) => {
      const next = { ...e };
      for (const key of SECTION_FIELDS[section]) delete next[key];
      return next;
    });
  };

  const patchDraft = (changes: Partial<TaskDraft>) => setEdits((e) => ({ ...e, ...changes }));

  // Properties have no edit mode: each change is saved on its own, like the Column select.
  const saveProperty = async (patch: Partial<TaskDraft>) => {
    if (!task || savingTask) return;
    const changes = changedFields(task, { ...draftFromTask(task), ...patch });
    if (Object.keys(changes).length === 0) return;
    setSavingTask(true);
    const ok = await apiMutate(apiV1ProjectTaskPath(projectId, task.id), {
      method: 'PATCH',
      headers: jsonHeaders,
      body: JSON.stringify({ boardTask: changes }),
    });
    setSavingTask(false);
    if (!ok) return;
    router.reload({ only: ['selected_task', 'task_activities'] });
  };

  const saveField = async (key: string, value: TaskFieldValue) => {
    if (!task) return false;
    const ok = await apiMutate(apiV1ProjectTaskPath(projectId, task.id), {
      method: 'PATCH',
      headers: jsonHeaders,
      body: JSON.stringify({ boardTask: { fields: { [key]: value } } }),
    });
    if (ok) router.reload({ only: ['selected_task', 'task_activities'] });
    return ok;
  };

  const saveSection = async (section: EditSection) => {
    if (!task || !draft || savingTask) return;
    // Fields of the other sections stay at their saved values, so one check never saves another's open edit.
    const scoped: TaskDraft = { ...draftFromTask(task) };
    for (const key of SECTION_FIELDS[section]) Object.assign(scoped, { [key]: draft[key] });
    const changes = changedFields(task, scoped);
    if (Object.keys(changes).length === 0) {
      closeSection(section);
      return;
    }
    setSavingTask(true);
    setSavingSection(section);
    const ok = await apiMutate(apiV1ProjectTaskPath(projectId, task.id), {
      method: 'PATCH',
      headers: jsonHeaders,
      body: JSON.stringify({ boardTask: changes }),
    });
    setSavingTask(false);
    setSavingSection(null);
    if (!ok) return;
    // On success the cable refreshes selectedTask, and the effect above clears the pending values.
    if (typeof changes.title === 'string') setPendingTitle(changes.title);
    if (typeof changes.description === 'string') setPendingDesc(changes.description);
    closeSection(section);
    router.reload({ only: ['selected_task', 'task_activities'] });
  };

  const cancelOnEscape = (section: EditSection) => (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') closeSection(section);
  };

  const startEditComment = (c: TaskComment) => {
    setEditingCommentId(c.id);
    setEditingCommentBody(c.body);
  };

  const cancelEditComment = () => {
    setEditingCommentId(null);
    setEditingCommentBody('');
  };

  const saveEditComment = async (commentId: number) => {
    if (!task) return;
    const body = editingCommentBody.trim();
    if (!body) return;
    setSavingCommentEdit(true);
    const saved = await editTaskComment(projectId, task.id, commentId, body);
    setSavingCommentEdit(false);
    if (saved) cancelEditComment();
  };

  const startReply = (threadId: number) => {
    if (replyTo !== threadId) setReplyBody('');
    setReplyTo(threadId);
  };

  const cancelReply = () => {
    setReplyTo(null);
    setReplyBody('');
  };

  const handleSubmitReply = async () => {
    if (!task || replyTo === null || !replyBody.trim()) return;
    setSubmittingReply(true);
    if (await addTaskComment(projectId, task.id, replyBody.trim(), [], replyTo)) cancelReply();
    setSubmittingReply(false);
  };

  const confirmDeleteComment = async () => {
    if (!task || commentToDelete === null) return;
    setDeletingComment(true);
    const deleted = await deleteTaskComment(projectId, task.id, commentToDelete);
    setDeletingComment(false);
    if (deleted) setCommentToDelete(null);
  };

  const moveToColumn = async (columnId: string) => {
    if (!task) return;
    setMovingTo(columnId);
    const moved = await apiMutate(moveApiV1ProjectTaskPath(projectId, task.id), {
      method: 'PATCH',
      headers: jsonHeaders,
      body: JSON.stringify({ columnId: Number(columnId) }),
    });
    if (!moved) {
      setMovingTo(null);
      return;
    }
    const group = multi && currentBoardKey && columnsByBoard ? groupOfColumn(columnsByBoard, Number(columnId)) : null;
    if (group && group.board?.key !== currentBoardKey) {
      notifyMovedOffBoard({
        projectId,
        what: `#${task.number}`,
        taskNumber: task.number,
        board: group.board,
        columnName: group.columns.find((c) => c.id === Number(columnId))?.name ?? '',
      });
    }
    router.reload({ only: ['tasks', 'selected_task', 'task_journey'], onFinish: () => setMovingTo(null) });
  };

  const handleSubmitComment = async () => {
    if (!commentBody.trim() || !task) return;
    setSubmittingComment(true);
    if (await addTaskComment(projectId, task.id, commentBody.trim(), commentTags)) {
      setCommentBody('');
      setCommentTags([]);
    }
    setSubmittingComment(false);
  };

  const handleTriggerWorkflow = useCallback(async () => {
    if (!task) return;
    setTriggeringWorkflow(true);
    const triggered = await apiMutate(triggerWorkflowApiV1ProjectTaskPath(projectId, task.id), {
      method: 'POST',
      headers: jsonHeaders,
    });
    if (triggered) router.reload({ only: ['selected_task', 'task_workflow_runs', 'task_activities'] });
    setTriggeringWorkflow(false);
  }, [projectId, task]);

  const handleToggleArchive = useCallback(async () => {
    if (!task) return;
    setArchiving(true);
    const path = task.archived
      ? unarchiveApiV1ProjectTaskPath(projectId, task.id)
      : archiveApiV1ProjectTaskPath(projectId, task.id);
    if (await apiMutate(path, { method: 'PATCH', headers: jsonHeaders })) {
      router.reload({ only: ['tasks', 'selected_task'] });
    }
    setArchiving(false);
  }, [projectId, task]);

  const handleDeleteGate = useCallback(
    async (gateId: number) => {
      if (!task) return;
      setDeletingGateId(gateId);
      await deleteTaskGate(projectId, task.id, gateId);
      router.reload({ only: ['selected_task'] });
      setDeletingGateId(null);
    },
    [projectId, task],
  );

  const handleAssetFiles = useCallback(
    async (files: File[]) => {
      if (!task || files.length === 0 || assetUploadTotal > 0) return;
      setAssetUploadDone(0);
      setAssetUploadTotal(files.length);
      try {
        await uploadTaskAssets(projectId, task.id, files, setAssetUploadDone);
      } finally {
        setAssetUploadTotal(0);
      }
    },
    [projectId, task, assetUploadTotal],
  );

  const handleDeleteAsset = useCallback(
    async (assetId: number) => {
      if (!task) return;
      await deleteTaskAsset(projectId, task.id, assetId);
    },
    [projectId, task],
  );

  const handleUnshareAsset = useCallback(
    async (assetId: number) => {
      if (!task) return;
      await unshareTaskAsset(projectId, task.id, assetId);
    },
    [projectId, task],
  );

  // Nothing open and nothing requested — stay unmounted, same as before.
  if (!task && pendingTaskNumber === null) return null;

  // A click landed and the request for it hasn't resolved yet (opening fresh, or switching from
  // whatever task — if any — was already showing). Keep the drawer's own chrome (size, padding,
  // header/tabs shape) so the real content that replaces this doesn't shift anything when it
  // lands, and skip straight to skeleton content instead of a stale or empty panel.
  if (!task || (pendingTaskNumber !== null && pendingTaskNumber !== task.number)) {
    return (
      <Drawer
        opened
        onClose={requestClose}
        position="right"
        size={wide ? DRAWER_SIZE_WIDE : DRAWER_SIZE}
        withCloseButton={false}
        padding={0}
        styles={{
          content: { display: 'flex', flexDirection: 'column', overflow: 'hidden' },
          body: { flex: 1, display: 'flex', flexDirection: 'column', overflow: 'hidden' },
        }}
      >
        <TaskDetailSkeleton onClose={requestClose} />
      </Drawer>
    );
  }

  const taskColumn = columns.find((c) => c.id === task.boardColumnId);
  const columnWorkflowBinding = taskColumn?.workflowBinding ?? null;
  const hasActiveRun = (task.recentWorkflowRuns ?? []).some((r) => WORKFLOW_ACTIVE_STATES.has(r.state));
  const canTriggerWorkflow = columnWorkflowBinding && !hasActiveRun;
  // A task keeps its run history wherever it is parked — a workflow that finishes usually moves the
  // task out of the bound column, and gating the run surfaces on the binding hid the history (and
  // the session shortcut) exactly then. The runs themselves decide; the binding only decides whether
  // a *new* run can be started from here (canTriggerWorkflow).
  const hasRuns = (workflowRuns ?? []).length > 0;
  const showRuns = !!columnWorkflowBinding || hasRuns;
  const assetsCount = (taskAssets ?? []).length || task.assetsCount || 0;
  const taskPagePath = companyProjectTaskPath(projectId, task.number);

  const headerSection = (
    <Box style={{ display: 'flex', flexDirection: 'column', gap: 10, marginBottom: 18 }}>
      <Box style={{ display: 'flex', alignItems: 'flex-start', justifyContent: 'space-between', gap: 8 }}>
        {isEditing('title') && draft ? (
          <textarea
            ref={fitToContent}
            className={styles.ptTitle}
            aria-label="Title"
            // The drawer reads Escape on the window before this field does; the attribute keeps it to
            // cancelling the edit, instead of also asking to discard the draft the cancel just dropped.
            data-mantine-stop-propagation
            value={draft.title}
            rows={1}
            onChange={(e) => {
              patchDraft({ title: e.currentTarget.value });
              fitToContent(e.currentTarget);
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                if (draft.title.trim() !== '') saveSection('title');
              }
              cancelOnEscape('title')(e);
            }}
            autoFocus
          />
        ) : (
          <Box style={{ display: 'flex', alignItems: 'baseline', gap: 8, minWidth: 0 }}>
            <div
              className={styles.ptTitle}
              data-testid="task-title"
              style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}
            >
              {pendingTitle ?? task.title}
            </div>
            <CopyButton value={String(task.number)}>
              {({ copied, copy }) => (
                <Tooltip label={copied ? 'Copied' : 'Copy number'} withArrow>
                  <Text c="dimmed" style={{ flexShrink: 0, whiteSpace: 'nowrap', cursor: 'pointer' }} onClick={copy}>
                    #{task.number}
                  </Text>
                </Tooltip>
              )}
            </CopyButton>
          </Box>
        )}
        {canExecute && (
          <InlineEditActions
            label="title"
            editing={isEditing('title')}
            saving={savingSection === 'title'}
            canSave={(draft?.title ?? '').trim() !== ''}
            onEdit={() => startEdit('title')}
            onSave={() => saveSection('title')}
            onCancel={() => closeSection('title')}
          />
        )}
      </Box>

      {/* Status chips: type, priority, workflow */}
      <Box style={{ display: 'flex', flexWrap: 'wrap', gap: 7, alignItems: 'center' }}>
        {task.taskType && task.taskType !== 'not_specified' && (
          <Box
            style={{
              fontSize: 10,
              fontWeight: 600,
              letterSpacing: '0.05em',
              textTransform: 'uppercase',
              padding: '2px 8px',
              borderRadius: 4,
              border: '1px solid rgba(209,207,205,0.12)',
              background: 'rgba(209,207,205,0.05)',
              color: 'var(--mantine-color-dimmed)',
              display: 'inline-flex',
              alignItems: 'center',
              gap: 5,
            }}
          >
            {task.taskType.replace('_', ' ')}
          </Box>
        )}
        {task.priority && (
          <Box
            style={{
              fontSize: 10,
              fontWeight: 600,
              letterSpacing: '0.05em',
              textTransform: 'uppercase',
              padding: '2px 8px',
              borderRadius: 4,
              border: '1px solid rgba(209,207,205,0.12)',
              background: 'rgba(209,207,205,0.05)',
              color: 'var(--mantine-color-dimmed)',
              display: 'inline-flex',
              alignItems: 'center',
              gap: 5,
            }}
          >
            {task.priority}
          </Box>
        )}
        {columnWorkflowBinding && (
          <Box
            style={{
              fontSize: 10,
              fontWeight: 600,
              padding: '2px 8px',
              borderRadius: 4,
              border: '1px solid var(--mantine-color-brand-light-hover)',
              background: 'var(--mantine-color-brand-light)',
              color: 'var(--app-primary-strong)',
              display: 'inline-flex',
              alignItems: 'center',
              gap: 5,
            }}
          >
            <IconBolt size={11} />
            {columnWorkflowBinding.workflowName}
          </Box>
        )}
      </Box>
    </Box>
  );

  const propertiesSection = (
    <Box style={{ marginBottom: 20 }}>
      {/* sec-label */}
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
        <span>Properties</span>
      </Box>

      {/* props grid */}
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
          value={movingTo ?? String(task.boardColumnId)}
          onChange={(v) => {
            if (v && v !== String(task.boardColumnId)) moveToColumn(v);
          }}
          aria-label="Column"
          size="xs"
          variant="unstyled"
          styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
          rightSection={movingTo ? <Loader size={12} aria-label="Moving" /> : undefined}
          disabled={!canExecute || movingTo !== null}
        />

        {multi && (
          <>
            <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
              Boards
            </Text>
            <TaskBoardsLine projectId={projectId} taskNumber={task.number} boards={task.columnBoards ?? []} />
          </>
        )}

        <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
          Type
        </Text>
        {canExecute ? (
          <Select
            data={TASK_TYPE_OPTIONS}
            value={task.taskType}
            onChange={(v) => v && saveProperty({ taskType: v as TaskDraft['taskType'] })}
            disabled={savingTask}
            aria-label="Type"
            size="xs"
            variant="unstyled"
            styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
          />
        ) : (
          <Text size="sm">{TASK_TYPE_OPTIONS.find((o) => o.value === task.taskType)?.label ?? task.taskType}</Text>
        )}

        <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
          Priority
        </Text>
        {canExecute ? (
          <Select
            data={PRIORITY_OPTIONS}
            value={task.priority ?? ''}
            onChange={(v) => saveProperty({ priority: v || null })}
            disabled={savingTask}
            aria-label="Priority"
            clearable
            size="xs"
            variant="unstyled"
            styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
          />
        ) : (
          <Text size="sm">{PRIORITY_OPTIONS.find((o) => o.value === (task.priority ?? ''))?.label}</Text>
        )}

        <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
          Assignee
        </Text>
        {canExecute ? (
          <Select
            data={assigneeSelectData(members, teams)}
            value={draftFromTask(task).assigneeKey}
            onChange={(v) => saveProperty({ assigneeKey: v })}
            disabled={savingTask}
            aria-label="Assignee"
            clearable
            searchable
            size="xs"
            variant="unstyled"
            styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
          />
        ) : (
          <Text size="sm">{task.assigneeTeamName ?? task.assigneeName ?? 'Unassigned'}</Text>
        )}

        {/* Parent epic — for non-epic tasks */}
        {task.taskType !== 'epic' && parentEpicOptions.length > 0 && (
          <>
            <Text size="xs" c="dimmed" style={{ lineHeight: '24px' }}>
              Parent Epic
            </Text>
            {canExecute ? (
              <Select
                data={parentEpicOptions}
                value={draftFromTask(task).parentTaskId}
                onChange={(v) => saveProperty({ parentTaskId: v })}
                disabled={savingTask}
                aria-label="Parent Epic"
                clearable
                searchable
                size="xs"
                variant="unstyled"
                styles={{ input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } }}
              />
            ) : (
              <Text size="sm">
                {parentEpicOptions.find((o) => o.value === String(task.parentTaskId ?? ''))?.label ?? 'None'}
              </Text>
            )}
          </>
        )}

        <Text size="xs" c="dimmed" style={{ alignSelf: 'flex-start', paddingTop: 5 }}>
          Tags
        </Text>
        <InlineTagsEditor
          tags={task.tags ?? []}
          onChange={(tags) => saveProperty({ tags })}
          disabled={!canExecute || savingTask}
          suggestions={knownTags}
        />

        <TaskFieldRows fields={boardFields} values={task.fields ?? {}} canEdit={canExecute} onSave={saveField} />

        <Text size="xs" c="dimmed">
          Created
        </Text>
        <Text size="xs" c="dimmed">
          {formatDateTime(task.createdAt)}
        </Text>
      </Box>
    </Box>
  );

  const mainSections = (
    <>
      <Box style={{ marginBottom: 18, display: 'flex', alignItems: 'flex-start', gap: 8 }}>
        <Box style={{ flex: 1, minWidth: 0 }}>
          {isEditing('description') && draft ? (
            <textarea
              ref={fitToContent}
              className={styles.ptDesc}
              aria-label="Description"
              data-mantine-stop-propagation
              value={draft.description}
              rows={3}
              onChange={(e) => {
                patchDraft({ description: e.currentTarget.value });
                fitToContent(e.currentTarget);
              }}
              onKeyDown={cancelOnEscape('description')}
            />
          ) : (
            <div
              className={styles.ptDesc}
              style={{
                color:
                  (pendingDesc ?? task.description)
                    ? 'var(--mantine-color-dimmed)'
                    : 'var(--mantine-color-placeholder)',
              }}
            >
              {(pendingDesc ?? task.description) ? (
                <Box className={styles.commentMd}>
                  <Markdown remarkPlugins={[remarkGfm]} components={{ a: MarkdownLink }}>
                    {pendingDesc ?? task.description ?? ''}
                  </Markdown>
                </Box>
              ) : (
                <span style={{ color: 'var(--mantine-color-placeholder)', fontStyle: 'italic' }}>No description</span>
              )}
            </div>
          )}
        </Box>
        {canExecute && (
          <InlineEditActions
            label="description"
            editing={isEditing('description')}
            saving={savingSection === 'description'}
            onEdit={() => startEdit('description')}
            onSave={() => saveSection('description')}
            onCancel={() => closeSection('description')}
          />
        )}
      </Box>

      {/* Latest run summary (AC-19) — whenever the task has runs, bound column or not */}
      {hasRuns && (
        <LatestRunTile run={(workflowRuns ?? [])[0]} projectId={projectId} onViewRuns={() => setTab('runs')} />
      )}

      {/* Child tasks — for epics */}
      {task.taskType === 'epic' && (
        <Box>
          <Group justify="space-between" mb={4}>
            <Text size="xs" c="dimmed" fw={600} tt="uppercase">
              Child Tasks ({childTasks.length})
            </Text>
          </Group>
          {childTasks.length === 0 ? (
            <Text size="xs" c="dimmed">
              No child tasks yet
            </Text>
          ) : (
            <Stack gap={2}>
              {childTasks.map((child) => (
                <UnstyledButton
                  key={child.id}
                  onClick={() => onOpenTaskNumber(child.number)}
                  px={6}
                  py={4}
                  style={{
                    borderRadius: 4,
                    display: 'flex',
                    alignItems: 'center',
                    gap: 8,
                    transition: 'background 0.1s',
                  }}
                  className={styles.childTaskRow}
                >
                  <Badge
                    size="xs"
                    variant="filled"
                    style={{
                      backgroundColor: TASK_TYPE_COLORS[child.taskType] ?? 'var(--app-text-tertiary)',
                      color: 'var(--app-on-primary)',
                      fontSize: 10,
                      fontWeight: 600,
                      flexShrink: 0,
                    }}
                  >
                    {child.taskType.replace('_', ' ')}
                  </Badge>
                  <Text size="xs" c="brand" style={{ flex: 1 }} lineClamp={1}>
                    {child.title}
                  </Text>
                </UnstyledButton>
              ))}
            </Stack>
          )}
        </Box>
      )}

      {/* Parent epic link — for non-epic tasks with parent */}
      {task.taskType !== 'epic' && task.parentTaskId && (
        <Box>
          <Text size="xs" c="dimmed" fw={600} tt="uppercase" mb={4}>
            Parent Epic
          </Text>
          {parentLinkNumber ? (
            <UnstyledButton onClick={() => onOpenTaskNumber(parentLinkNumber)}>
              <Text
                size="sm"
                c="brand"
                style={{ textDecoration: 'none' }}
                onMouseEnter={(e: React.MouseEvent<HTMLElement>) => {
                  e.currentTarget.style.textDecoration = 'underline';
                }}
                onMouseLeave={(e: React.MouseEvent<HTMLElement>) => {
                  e.currentTarget.style.textDecoration = 'none';
                }}
              >
                {parentTaskTitle}
              </Text>
            </UnstyledButton>
          ) : (
            // Archived (or otherwise not-loaded) epic: still name it, but there is no
            // board card to open, so it is plain text rather than a dead link.
            <Text size="sm">{parentTaskTitle ?? `#${task.parentTaskNumber}`}</Text>
          )}
        </Box>
      )}

      {task.trackerIssues && task.trackerIssues.length > 0 && (
        <Box>
          <Group gap={6} mb={4}>
            <ThemeIcon size={18} variant="light" color="blue" radius="xl">
              <IconTicket size={12} />
            </ThemeIcon>
            <Text size="xs" c="dimmed" fw={600} tt="uppercase">
              Tracker issues ({task.trackerIssues.length})
            </Text>
          </Group>
          <Stack gap={4}>
            {task.trackerIssues.map((issue) => {
              const label = `${TRACKER_LABELS[issue.provider] ?? issue.provider} · ${issue.key}`;
              return issue.url ? (
                <Text
                  key={`${issue.provider}:${issue.key}`}
                  component="a"
                  href={issue.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  size="sm"
                >
                  {label}
                </Text>
              ) : (
                <Text key={`${issue.provider}:${issue.key}`} size="sm">
                  {label}
                </Text>
              );
            })}
          </Stack>
        </Box>
      )}

      {task.pullRequests && task.pullRequests.length > 0 && (
        <Box>
          <Group gap={6} mb={4}>
            <ThemeIcon size={18} variant="light" color="violet" radius="xl">
              <IconGitPullRequest size={12} />
            </ThemeIcon>
            <Text size="xs" c="dimmed" fw={600} tt="uppercase">
              Pull requests ({task.pullRequests.length})
            </Text>
          </Group>
          <Stack gap={6}>
            {task.pullRequests.map((pr) => {
              const name = pr.repository && pr.number ? `${pr.repository}#${pr.number}` : (pr.key ?? pr.number);
              const label = [name, pr.title].filter(Boolean).join(' · ');
              const how =
                pr.openedBy === 'agent'
                  ? `Opened by an agent${pr.workflowName ? ` in ${pr.workflowName}` : ''}`
                  : `Linked by a trigger${pr.workflowName ? ` of ${pr.workflowName}` : ''}`;
              return (
                <Box key={pr.id}>
                  {pr.url ? (
                    <Text component="a" href={pr.url} target="_blank" rel="noopener noreferrer" size="sm">
                      {label}
                    </Text>
                  ) : (
                    <Text size="sm">{label}</Text>
                  )}
                  <Text size="xs" c="dimmed">
                    {how}
                  </Text>
                </Box>
              );
            })}
          </Stack>
        </Box>
      )}

      {reviewGates.length > 0 && (
        <Box>
          <Group gap={6} mb={4}>
            <ThemeIcon size={18} variant="light" color="violet" radius="xl">
              <IconHourglass size={12} />
            </ThemeIcon>
            <Text size="xs" c="dimmed" fw={600} tt="uppercase">
              Waiting for review
            </Text>
          </Group>
          <Stack gap={4}>
            {reviewGates.map((gate) => {
              const pageId = reviewGatePageId(gate);
              return (
                <Group key={gate.id} gap={8} align="center" wrap="nowrap">
                  {pageId ? (
                    <Text
                      component={Link}
                      href={companyProjectPagePath(projectId, pageId)}
                      size="xs"
                      c="brand"
                      style={{ flex: 1, minWidth: 0, textDecoration: 'none' }}
                      lineClamp={1}
                    >
                      {gateRoute(gate) ?? "A member's verdict on the page runs this column's workflow again"}
                    </Text>
                  ) : (
                    <Text size="xs" c="dimmed" style={{ flex: 1, minWidth: 0 }} lineClamp={1}>
                      {gateRoute(gate) ?? "A member's verdict runs this column's workflow again"}
                    </Text>
                  )}
                  <Text size="xs" c="dimmed" style={{ fontSize: 11, flexShrink: 0 }}>
                    {gateDetail(gate)}
                  </Text>
                  {canExecute && (
                    <ActionIcon
                      size="xs"
                      variant="subtle"
                      color="gray"
                      aria-label={`Delete gate ${gate.id}`}
                      onClick={() => handleDeleteGate(gate.id)}
                      loading={deletingGateId === gate.id}
                    >
                      <IconX size={12} />
                    </ActionIcon>
                  )}
                </Group>
              );
            })}
          </Stack>
        </Box>
      )}

      {/* CI gates — pending, passed, failed and stale. A stale gate is the case this panel exists
              for: its webhook never arrived, reconciliation could not get a verdict either, and it is
              now waiting on a person rather than on CI. */}
      {gatesForPanel.length > 0 && (
        <Box>
          <Group gap={6} mb={4}>
            <ThemeIcon size={18} variant="light" color={hasStaleGate ? 'orange' : 'yellow'} radius="xl">
              {hasStaleGate ? <IconAlertCircle size={12} /> : <IconHourglass size={12} />}
            </ThemeIcon>
            <Text size="xs" c="dimmed" fw={600} tt="uppercase">
              CI Gates ({gatesForPanel.length})
            </Text>
          </Group>
          <Stack gap={4}>
            {gatesForPanel.map((wait) => {
              const kind = gateCiStatus(wait);
              const link = gateLink(wait);
              const detail = gateDetail(wait);

              return (
                // One line per gate, stale ones included: why reconciliation gave up is prose,
                // so it lives in the chip's tooltip rather than as a second line under the row.
                <Group key={wait.id} gap={8} align="center" wrap="nowrap">
                  {/* A floor, not a fixed width: every state word fits inside it so the links
                          still align, but a chip that ever outgrew it would widen the column
                          rather than have its label clipped by the badge's ellipsis. */}
                  <Box miw={GATE_CHIP_WIDTH} style={{ flexShrink: 0 }}>
                    <GateStatusChip status={kind} tooltip={gateTooltip(wait)} />
                  </Box>
                  {link ? (
                    <Text
                      component="a"
                      href={link.href}
                      target="_blank"
                      rel="noopener noreferrer"
                      size="xs"
                      c="brand"
                      style={{
                        display: 'flex',
                        alignItems: 'center',
                        gap: 4,
                        flex: 1,
                        minWidth: 0,
                        textDecoration: 'none',
                      }}
                    >
                      <IconLink size={10} style={{ flexShrink: 0 }} />
                      <Box
                        component="span"
                        style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}
                      >
                        {link.label}
                      </Box>
                    </Text>
                  ) : (
                    // A gate whose metadata carries no linkable reference still has to say what
                    // it is waiting on, and the chip only carries the state.
                    <Text size="xs" c="dimmed" style={{ flex: 1, minWidth: 0 }} lineClamp={1}>
                      {wait.gateType.replace(/_/g, ' ')}
                    </Text>
                  )}
                  {/* Age, TTL and an unusual conclusion — what the chip cannot say on its own:
                          "waiting" reads very differently at two minutes and at eleven hours. */}
                  {detail && (
                    <Text size="xs" c="dimmed" style={{ fontSize: 11, flexShrink: 0 }}>
                      {detail}
                    </Text>
                  )}
                  {canExecute && GATE_UNRESOLVED_STATUSES.has(kind) && (
                    <ActionIcon
                      size="xs"
                      variant="subtle"
                      color="gray"
                      aria-label={`Delete gate ${wait.id}`}
                      onClick={() => handleDeleteGate(wait.id)}
                      loading={deletingGateId === wait.id}
                    >
                      <IconX size={12} />
                    </ActionIcon>
                  )}
                </Group>
              );
            })}
          </Stack>
        </Box>
      )}
    </>
  );

  const body = (
    <>
      {/* Panel bar — icon actions on both sides; the drawer shows the title between them */}
      <Box
        style={{
          display: 'flex',
          alignItems: 'center',
          gap: 4,
          padding: '12px 16px',
          borderBottom: '1px solid var(--app-border-default)',
          flexShrink: 0,
        }}
      >
        {variant === 'drawer' && (
          <>
            <ActionIcon variant="subtle" size="sm" title={wide ? 'Collapse' : 'Expand'} onClick={() => setWide(!wide)}>
              {wide ? <IconArrowsMinimize size={16} /> : <IconArrowsMaximize size={16} />}
            </ActionIcon>
            <Tooltip label="Open as page" withArrow>
              <ActionIcon component={Link} href={taskPagePath} variant="subtle" size="sm" aria-label="Open as page">
                <IconArrowUpRight size={16} />
              </ActionIcon>
            </Tooltip>
          </>
        )}
        <CopyButton value={`${window.location.origin}${taskPagePath}`}>
          {({ copied, copy }) => (
            <Tooltip label={copied ? 'Link copied' : 'Copy link'} withArrow>
              <ActionIcon variant="subtle" size="sm" aria-label="Copy link to task" onClick={copy}>
                {copied ? <IconCheck size={16} /> : <IconLink size={16} />}
              </ActionIcon>
            </Tooltip>
          )}
        </CopyButton>
        <Box style={{ flex: 1 }} />
        {canExecute && canTriggerWorkflow && (
          <Button
            {...phName('task_run_workflow')}
            data-ph-unmask
            size="compact-sm"
            leftSection={<IconPlayerPlay size={13} />}
            onClick={handleTriggerWorkflow}
            loading={triggeringWorkflow}
            styles={{
              root: {
                background: 'var(--app-primary)',
                color: 'var(--app-on-primary)',
                border: 'none',
                fontWeight: 600,
                fontSize: 13,
                height: 28,
                paddingLeft: 10,
                paddingRight: 10,
              },
            }}
          >
            Run workflow
          </Button>
        )}
        {canExecute && (
          <Tooltip label={task.archived ? 'Unarchive' : 'Archive'}>
            <ActionIcon
              variant="subtle"
              color={task.archived ? 'brand' : 'gray'}
              size="sm"
              onClick={handleToggleArchive}
              loading={archiving}
              aria-label={task.archived ? 'Unarchive task' : 'Archive task'}
            >
              {task.archived ? <IconArchiveOff size={16} /> : <IconArchive size={16} />}
            </ActionIcon>
          </Tooltip>
        )}
        {canExecute && (
          <ActionIcon
            variant="subtle"
            size="sm"
            title="Delete"
            onClick={() => setDeleteConfirm(true)}
            style={{ color: 'var(--mantine-color-dimmed)' }}
            className={styles.dangerHover}
          >
            <IconTrash size={16} />
          </ActionIcon>
        )}
        {variant === 'drawer' && (
          <ActionIcon variant="subtle" size="sm" title="Close" onClick={requestClose}>
            <IconX size={16} />
          </ActionIcon>
        )}
      </Box>

      <Box style={{ padding: '20px 20px 0' }}>{headerSection}</Box>

      <Tabs
        value={tab}
        onChange={setTab}
        style={{ flex: 1, display: 'flex', flexDirection: 'column', overflow: 'hidden' }}
        classNames={{
          tab: styles.detailTab,
          list: styles.detailTabsList,
        }}
      >
        <Tabs.List>
          <Tabs.Tab value="details">Details</Tabs.Tab>
          {showRuns && <Tabs.Tab value="runs">Runs ({(workflowRuns ?? []).length})</Tabs.Tab>}
          <Tabs.Tab value="comments">
            Comments ({(comments ?? []).length > 0 ? (comments ?? []).length : task.commentsCount})
          </Tabs.Tab>
          <Tabs.Tab value="assets" data-tour="task-assets-tab">
            Assets ({assetsCount})
          </Tabs.Tab>
          <Tabs.Tab value="activity">Activity</Tabs.Tab>
          {journey && <Tabs.Tab value="journey">Journey</Tabs.Tab>}
          <Tabs.Tab value="statistics">Analytics</Tabs.Tab>
        </Tabs.List>

        {/* Details — fully editable fields */}
        <Tabs.Panel value="details" style={{ flex: 1, overflow: 'auto', padding: 20 }}>
          {variant === 'page' ? (
            <Box className={styles.taskPageColumns}>
              <Box style={{ minWidth: 0 }}>{mainSections}</Box>
              <Box component="aside">{propertiesSection}</Box>
            </Box>
          ) : (
            <>
              {propertiesSection}
              {mainSections}
            </>
          )}
        </Tabs.Panel>

        {/* Runs tab — hidden only for manual tasks that never ran (AC-22) */}
        {showRuns && (
          <TaskRunsPanel
            runs={workflowRuns ?? []}
            projectId={projectId}
            canRetry={canExecute && !!columnWorkflowBinding}
            retrying={triggeringWorkflow}
            onRetry={handleTriggerWorkflow}
            budget={<TaskBudgetSection projectId={projectId} task={task} canExecute={canExecute} />}
          />
        )}

        {/* Comments — composer on top, filter row below (AC-24) */}
        <Tabs.Panel value="comments" style={{ flex: 1, overflow: 'auto', padding: 20 }}>
          {/* Composer */}
          {canExecute && (
            <Box style={{ paddingBottom: 20, marginBottom: 4, borderBottom: '1px solid var(--app-border-default)' }}>
              <MentionEditor
                placeholder="Write a comment… @ to ask someone (⌘+Enter to send)"
                ariaLabel="Comment"
                value={commentBody}
                onChange={setCommentBody}
                candidates={mentionCandidates}
                minRows={3}
                maxRows={6}
                onSubmit={handleSubmitComment}
              />
              {/* Tag toggles */}
              <Box style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 10 }}>
                {COMMENT_TAG_SUGGESTIONS.map((tag) => {
                  const active = commentTags.includes(tag);
                  return (
                    <Box
                      key={tag}
                      component="button"
                      onClick={() =>
                        setCommentTags((prev) => (prev.includes(tag) ? prev.filter((t) => t !== tag) : [...prev, tag]))
                      }
                      style={{
                        fontSize: 11,
                        fontWeight: 500,
                        letterSpacing: '0.02em',
                        padding: '4px 10px',
                        borderRadius: 5,
                        border: `1px solid ${active ? 'var(--mantine-color-brand-light-hover)' : 'rgba(209,207,205,0.14)'}`,
                        background: active ? 'var(--mantine-color-brand-light)' : 'rgba(209,207,205,0.05)',
                        color: active ? 'var(--app-primary)' : 'var(--mantine-color-dimmed)',
                        cursor: 'pointer',
                        lineHeight: 1,
                        transition: 'all .12s',
                        fontFamily: 'inherit',
                      }}
                    >
                      {tag
                        .split('_')
                        .map((w) => w.charAt(0).toUpperCase() + w.slice(1))
                        .join('_')}
                    </Box>
                  );
                })}
              </Box>
              {/* Send row */}
              <Box style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginTop: 12 }}>
                <Text style={{ fontSize: 11, color: 'var(--mantine-color-placeholder)' }}>⌘ + Enter to send</Text>
                <Button
                  size="compact-sm"
                  rightSection={<IconSend size={13} />}
                  onClick={handleSubmitComment}
                  loading={submittingComment}
                  disabled={!commentBody.trim()}
                  styles={{
                    root: {
                      background: commentBody.trim() ? 'var(--app-primary)' : undefined,
                      color: commentBody.trim() ? 'var(--app-on-primary)' : undefined,
                      border: 'none',
                      fontWeight: 600,
                    },
                  }}
                >
                  Send
                </Button>
              </Box>
            </Box>
          )}

          {/* List header + filters */}
          <Box style={{ display: 'flex', alignItems: 'center', gap: 10, margin: '16px 0 4px' }}>
            <Text
              style={{
                fontSize: 11,
                letterSpacing: '0.06em',
                textTransform: 'uppercase',
                color: 'var(--mantine-color-placeholder)',
                fontWeight: 600,
                whiteSpace: 'nowrap',
              }}
            >
              Comments <span style={{ color: 'var(--mantine-color-dimmed)' }}>({filteredComments.length})</span>
            </Text>
            <Box style={{ display: 'flex', alignItems: 'center', gap: 6, marginLeft: 'auto' }}>
              <Select
                size="xs"
                data={AUTHOR_TYPES}
                value={authorFilter}
                onChange={(v) => setAuthorFilter(v ?? '')}
                clearable
                w={90}
                aria-label="Author type filter"
                styles={{ input: { fontSize: 12 } }}
              />
              <Select
                size="xs"
                data={[
                  { value: 'newest', label: 'Newest' },
                  { value: 'oldest', label: 'Oldest' },
                ]}
                defaultValue="newest"
                w={90}
                styles={{ input: { fontSize: 12 } }}
              />
              {/* Tag filter */}
              <Box
                style={{
                  display: 'flex',
                  alignItems: 'center',
                  gap: 5,
                  background: 'var(--app-bg-paper)',
                  border: '1px solid var(--app-border-default)',
                  borderRadius: 5,
                  padding: '0 9px',
                  height: 30,
                  transition: 'border-color .12s',
                }}
              >
                <IconTag size={12} color="var(--mantine-color-placeholder)" />
                <input
                  placeholder="Filter by tag"
                  value={tagFilter}
                  onChange={(e) => setTagFilter(e.currentTarget.value)}
                  style={{
                    background: 'transparent',
                    border: 'none',
                    outline: 'none',
                    color: 'var(--mantine-color-text)',
                    fontFamily: 'inherit',
                    fontSize: 12,
                    width: 96,
                  }}
                />
              </Box>
            </Box>
          </Box>

          {linkedCommentId !== null && !comments.some((c) => c.id === linkedCommentId) && (
            <Text size="sm" c="dimmed" py="sm" role="status">
              The linked comment is no longer on this task.
            </Text>
          )}

          {/* Comment list */}
          {visibleThreads.length === 0 ? (
            <Text size="sm" c="dimmed" ta="center" py="xl">
              No comments yet.
            </Text>
          ) : (
            visibleThreads.map(({ start, replies }) => (
              <Box key={start.id} className={styles.thread}>
                {[start, ...replies].map((c) => {
                  const isAgent = c.authorType === 'agent';
                  const initials = (c.authorName ?? 'U')
                    .split(' ')
                    .map((w: string) => w[0])
                    .join('')
                    .slice(0, 2)
                    .toUpperCase();
                  return (
                    <Box
                      component="article"
                      key={c.id}
                      id={`comment-${c.id}`}
                      ref={c.id === linkedCommentId ? scrollToLinkedComment : undefined}
                      className={
                        [c !== start && styles.reply, c.id === linkedCommentId && styles.linkedComment]
                          .filter(Boolean)
                          .join(' ') || undefined
                      }
                      aria-current={c.id === linkedCommentId ? 'location' : undefined}
                    >
                      {/* Comment header */}
                      <Box style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                        {/* Avatar */}
                        <Box
                          style={{
                            width: 26,
                            height: 26,
                            borderRadius: '50%',
                            flexShrink: 0,
                            display: 'flex',
                            alignItems: 'center',
                            justifyContent: 'center',
                            fontSize: 10,
                            fontWeight: 700,
                            background: isAgent
                              ? 'var(--mantine-color-brand-light)'
                              : 'var(--mantine-color-brand-light)',
                            border: '1px solid var(--mantine-color-brand-light-hover)',
                            color: 'var(--app-primary-strong)',
                          }}
                        >
                          {initials}
                        </Box>
                        <Text style={{ fontSize: 13, fontWeight: 600, color: 'var(--mantine-color-text)' }}>
                          {c.authorName ?? 'System'}
                        </Text>
                        {c.authorType && (
                          <Box
                            style={{
                              fontSize: 10,
                              fontWeight: 600,
                              letterSpacing: '0.05em',
                              padding: '1px 7px',
                              borderRadius: 4,
                              background: isAgent ? 'var(--mantine-color-brand-light)' : 'rgba(209,207,205,0.05)',
                              border: `1px solid ${isAgent ? 'var(--mantine-color-brand-light-hover)' : 'rgba(209,207,205,0.14)'}`,
                              color: isAgent ? 'var(--app-primary)' : 'var(--mantine-color-dimmed)',
                              textTransform: 'uppercase',
                            }}
                          >
                            {c.authorType}
                          </Box>
                        )}
                        <Text style={{ marginLeft: 'auto', fontSize: 11, color: 'var(--mantine-color-placeholder)' }}>
                          {formatDateTime(c.createdAt)}
                        </Text>
                      </Box>

                      {/* Comment body */}
                      {editingCommentId === c.id ? (
                        <Box style={{ marginTop: 8 }}>
                          <MentionEditor
                            value={editingCommentBody}
                            onChange={setEditingCommentBody}
                            candidates={mentionCandidates}
                            onCancel={cancelEditComment}
                            ariaLabel="Edit comment"
                          />
                          <Group gap={8} mt={8}>
                            <Button
                              size="xs"
                              loading={savingCommentEdit}
                              disabled={editingCommentBody.trim() === ''}
                              onClick={() => saveEditComment(c.id)}
                            >
                              Save
                            </Button>
                            <Button size="xs" variant="subtle" color="gray" onClick={cancelEditComment}>
                              Cancel
                            </Button>
                          </Group>
                        </Box>
                      ) : (
                        <Box
                          className={styles.commentMd}
                          style={{ fontSize: 13, color: 'var(--mantine-color-dimmed)', lineHeight: 1.6, marginTop: 8 }}
                        >
                          <CommentMarkdown comment={c} />
                        </Box>
                      )}

                      <CommentQuestions
                        comment={c}
                        projectId={projectId}
                        taskId={task.id}
                        currentUserId={currentUserId}
                        teams={teams}
                        canWrite={canExecute}
                      />

                      {/* Tags */}
                      {c.tags && c.tags.length > 0 && (
                        <Box style={{ display: 'flex', flexWrap: 'wrap', gap: 4, marginTop: 6 }}>
                          {c.tags.map((t) => (
                            <Box
                              key={t}
                              style={{
                                fontSize: 10,
                                fontWeight: 600,
                                letterSpacing: '0.04em',
                                textTransform: 'uppercase',
                                padding: '2px 7px',
                                borderRadius: 4,
                                border: '1px solid rgba(209,207,205,0.14)',
                                background: 'rgba(209,207,205,0.05)',
                                color: 'var(--mantine-color-dimmed)',
                              }}
                            >
                              {t}
                            </Box>
                          ))}
                        </Box>
                      )}

                      {/* Actions */}
                      <Box style={{ display: 'flex', gap: 2, marginTop: 8 }}>
                        {editingCommentId !== c.id && canEditComment(c, currentUserId) && (
                          <>
                            <Box
                              component="button"
                              onClick={() => startEditComment(c)}
                              data-testid={`edit-comment-${c.id}`}
                              style={{
                                display: 'inline-flex',
                                alignItems: 'center',
                                gap: 5,
                                background: 'none',
                                border: 'none',
                                color: 'var(--mantine-color-placeholder)',
                                fontFamily: 'inherit',
                                fontSize: 12,
                                padding: '4px 8px',
                                borderRadius: 5,
                                cursor: 'pointer',
                                transition: 'color .12s, background .12s',
                              }}
                              className={styles.cmtAct}
                            >
                              <IconPencil size={13} />
                              Edit
                            </Box>
                            {!repliesByThread.has(c.id) && (
                              <Box
                                component="button"
                                onClick={() => setCommentToDelete(c.id)}
                                aria-label="Delete comment"
                                style={{
                                  display: 'inline-flex',
                                  alignItems: 'center',
                                  gap: 5,
                                  background: 'none',
                                  border: 'none',
                                  color: 'var(--mantine-color-placeholder)',
                                  fontFamily: 'inherit',
                                  fontSize: 12,
                                  padding: '4px 8px',
                                  borderRadius: 5,
                                  cursor: 'pointer',
                                  transition: 'color .12s, background .12s',
                                }}
                                className={styles.cmtAct}
                              >
                                <IconTrash size={13} />
                                Delete
                              </Box>
                            )}
                          </>
                        )}
                        {canExecute && (
                          <Box
                            component="button"
                            onClick={() => startReply(start.id)}
                            style={{
                              display: 'inline-flex',
                              alignItems: 'center',
                              gap: 5,
                              background: 'none',
                              border: 'none',
                              color: 'var(--mantine-color-placeholder)',
                              fontFamily: 'inherit',
                              fontSize: 12,
                              padding: '4px 8px',
                              borderRadius: 5,
                              cursor: 'pointer',
                              transition: 'color .12s, background .12s',
                            }}
                            className={styles.cmtAct}
                          >
                            <IconMessage size={13} />
                            Reply
                          </Box>
                        )}
                        <CopyButton value={`${window.location.origin}${taskPagePath}#comment-${c.id}`}>
                          {({ copied, copy }) => (
                            <Box
                              component="button"
                              onClick={copy}
                              style={{
                                display: 'inline-flex',
                                alignItems: 'center',
                                gap: 5,
                                background: 'none',
                                border: 'none',
                                color: 'var(--mantine-color-placeholder)',
                                fontFamily: 'inherit',
                                fontSize: 12,
                                padding: '4px 8px',
                                borderRadius: 5,
                                cursor: 'pointer',
                                transition: 'color .12s, background .12s',
                              }}
                              className={styles.cmtAct}
                            >
                              {copied ? <IconCheck size={13} /> : <IconLink size={13} />}
                              {copied ? 'Link copied' : 'Copy link'}
                            </Box>
                          )}
                        </CopyButton>
                      </Box>
                    </Box>
                  );
                })}
                {replyTo === start.id && (
                  <Box className={styles.reply}>
                    <MentionEditor
                      autoFocus
                      placeholder="Reply… @ to ask someone (⌘+Enter to send)"
                      ariaLabel="Reply"
                      value={replyBody}
                      onChange={setReplyBody}
                      candidates={mentionCandidates}
                      onSubmit={handleSubmitReply}
                      onCancel={cancelReply}
                    />
                    <Group gap={8} mt={8}>
                      <Button
                        size="xs"
                        loading={submittingReply}
                        disabled={!replyBody.trim()}
                        onClick={handleSubmitReply}
                      >
                        Send reply
                      </Button>
                      <Button size="xs" variant="subtle" color="gray" onClick={cancelReply}>
                        Cancel
                      </Button>
                    </Group>
                  </Box>
                )}
              </Box>
            ))
          )}
        </Tabs.Panel>

        {/* Assets — with upload and delete */}
        <Tabs.Panel value="assets" style={{ flex: 1, overflow: 'auto', padding: 20 }}>
          <Box
            style={{
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'space-between',
              marginBottom: 14,
            }}
          >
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
              }}
            >
              <IconCloudUpload size={14} color="var(--app-primary-strong)" />
              Assets
            </Box>
          </Box>

          {canExecute && (
            <Box mb="md">
              <FileDropZone
                onFiles={handleAssetFiles}
                disabled={isUploadingAssets}
                hint={
                  isUploadingAssets
                    ? `Uploading ${assetUploadDone} of ${assetUploadTotal}`
                    : 'Max file size: 1 GB · Multiple files supported'
                }
              />
            </Box>
          )}

          {/* Asset list */}
          {(taskAssets ?? []).length === 0 ? (
            <Text size="sm" c="dimmed" ta="center" py="xl">
              No assets attached.
            </Text>
          ) : (
            <Stack gap={8}>
              {(taskAssets ?? []).map((a) => {
                const ext = a.name.split('.').pop()?.toLowerCase() ?? '';
                const isPdf = ext === 'pdf';
                const isImg = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'svg'].includes(ext);
                const sizeStr = a.fileSize
                  ? a.fileSize < 1024
                    ? `${a.fileSize} B`
                    : a.fileSize < 1024 * 1024
                      ? `${(a.fileSize / 1024).toFixed(1)} KB`
                      : `${(a.fileSize / (1024 * 1024)).toFixed(1)} MB`
                  : null;
                const previewable = !!a.fileUrl && isCarouselPreviewable(getPreviewType(a.contentType, a.name));
                const fromIssue = a.trackerIssueKey ? `from ${a.trackerIssueKey}` : null;
                const subText = [fromIssue, a.contentType, sizeStr].filter(Boolean).join(' · ');
                return (
                  <Box
                    key={a.id}
                    style={{
                      display: 'flex',
                      alignItems: 'center',
                      gap: 10,
                      padding: '10px 12px',
                      border: '1px solid var(--app-border-default)',
                      borderRadius: 8,
                      background: 'var(--app-bg-paper)',
                    }}
                  >
                    {/* File type icon */}
                    <Box style={{ flexShrink: 0, color: 'var(--mantine-color-placeholder)' }}>
                      {isPdf ? (
                        <IconFileTypePdf size={18} />
                      ) : isImg ? (
                        <IconLayoutGrid size={18} />
                      ) : (
                        <IconCloudUpload size={18} />
                      )}
                    </Box>

                    {/* Name + sub */}
                    <Box style={{ flex: 1, minWidth: 0 }}>
                      {previewable ? (
                        <UnstyledButton
                          aria-label={`Preview ${a.name}`}
                          data-tour={isImg ? 'task-asset-image' : undefined}
                          onClick={() => setPreviewKey(`task-${a.id}`)}
                          style={{ display: 'block', maxWidth: '100%' }}
                        >
                          <Text
                            style={{ fontSize: 13, color: 'var(--mantine-color-text)', fontWeight: 500 }}
                            lineClamp={1}
                          >
                            {a.name}
                          </Text>
                        </UnstyledButton>
                      ) : (
                        <Text
                          style={{ fontSize: 13, color: 'var(--mantine-color-text)', fontWeight: 500 }}
                          lineClamp={1}
                        >
                          {a.name}
                        </Text>
                      )}
                      {subText && (
                        <Text style={{ fontSize: 11, color: 'var(--mantine-color-placeholder)' }}>{subText}</Text>
                      )}
                      <Text
                        component="time"
                        dateTime={a.createdAt}
                        title={formatDateTime(a.createdAt)}
                        style={{ display: 'block', fontSize: 11, color: 'var(--mantine-color-placeholder)' }}
                      >
                        Uploaded {formatDateTimeShort(a.createdAt)}
                      </Text>
                    </Box>

                    {/* Actions */}
                    <Box style={{ display: 'flex', alignItems: 'center', gap: 4 }}>
                      {a.shareUrl && (
                        <Tooltip label="Shared publicly">
                          <ActionIcon
                            component="a"
                            href={a.shareUrl}
                            target="_blank"
                            rel="noreferrer"
                            variant="subtle"
                            size="sm"
                            aria-label={`Public link to ${a.name}`}
                            style={{ color: 'var(--app-warning-fg)' }}
                          >
                            <IconWorld size={15} />
                          </ActionIcon>
                        </Tooltip>
                      )}
                      {a.shareUrl && canExecute && (
                        <Tooltip label="Stop sharing">
                          <ActionIcon
                            variant="subtle"
                            size="sm"
                            onClick={() => handleUnshareAsset(a.id)}
                            aria-label={`Stop sharing ${a.name}`}
                            style={{ color: 'var(--mantine-color-placeholder)' }}
                          >
                            <IconWorldOff size={15} />
                          </ActionIcon>
                        </Tooltip>
                      )}
                      {previewable && (
                        <Tooltip label="Preview">
                          <ActionIcon
                            variant="subtle"
                            size="sm"
                            aria-label={`Open preview of ${a.name}`}
                            onClick={() => setPreviewKey(`task-${a.id}`)}
                          >
                            <IconEye size={15} />
                          </ActionIcon>
                        </Tooltip>
                      )}
                      {a.fileUrl && (
                        <ActionIcon
                          component="a"
                          href={a.fileUrl}
                          target="_blank"
                          variant="subtle"
                          size="sm"
                          aria-label={`Download ${a.name}`}
                        >
                          <IconDownload size={15} />
                        </ActionIcon>
                      )}
                      {canExecute && (
                        <ActionIcon
                          variant="subtle"
                          size="sm"
                          aria-label={`Delete ${a.name}`}
                          onClick={() => handleDeleteAsset(a.id)}
                          className={styles.dangerHover}
                          style={{ color: 'var(--mantine-color-placeholder)' }}
                        >
                          <IconTrash size={15} />
                        </ActionIcon>
                      )}
                    </Box>
                  </Box>
                );
              })}
            </Stack>
          )}

          {(task.pages ?? []).length > 0 && (
            <Box mt="lg">
              <Text size="xs" fw={600} c="dimmed" mb={8} tt="uppercase">
                Pages
              </Text>
              <Stack gap={8}>
                {(task.pages ?? []).map((page) => (
                  <Box
                    key={page.id}
                    style={{
                      display: 'flex',
                      alignItems: 'center',
                      gap: 10,
                      padding: '10px 12px',
                      border: '1px solid var(--app-border-default)',
                      borderRadius: 8,
                      background: 'var(--app-bg-paper)',
                    }}
                  >
                    <IconWorldWww size={18} color="var(--mantine-color-placeholder)" style={{ flexShrink: 0 }} />
                    <Box style={{ flex: 1, minWidth: 0 }}>
                      <Link href={companyProjectPagePath(projectId, page.id)} style={{ textDecoration: 'none' }}>
                        <Text
                          style={{ fontSize: 13, color: 'var(--mantine-color-text)', fontWeight: 500 }}
                          lineClamp={1}
                        >
                          {page.title}
                        </Text>
                      </Link>
                      <Text size="xs" c="dimmed">
                        {page.latestVersion > 0 ? `Version ${page.latestVersion}` : 'No version yet'}
                        {page.reviewOpen ? ' · review open' : ''}
                      </Text>
                    </Box>
                  </Box>
                ))}
              </Stack>
            </Box>
          )}
        </Tabs.Panel>

        {/* Activity */}
        <Tabs.Panel value="activity" style={{ flex: 1, overflow: 'auto', padding: 20 }}>
          {(activities ?? []).length === 0 ? (
            <Text size="sm" c="dimmed" ta="center" py="xl">
              No activity yet.
            </Text>
          ) : (
            (activities ?? []).map((a) => (
              <TaskActivityEntry key={a.id} activity={a} projectId={projectId} taskId={task.id} />
            ))
          )}
        </Tabs.Panel>

        {journey && (
          <Tabs.Panel value="journey" style={{ flex: 1, overflow: 'auto', padding: 20 }}>
            <TaskJourney projectId={projectId} steps={journey} showBoards={multi} />
          </Tabs.Panel>
        )}

        {/* Analytics */}
        <Tabs.Panel value="statistics" p="md" style={{ flex: 1, overflow: 'auto' }}>
          {stats === undefined ? (
            <Stack gap="sm" pt={4}>
              <SimpleGrid cols={3} spacing="sm">
                {[0, 1, 2].map((i) => (
                  <Paper key={i} p="md" radius="md" withBorder>
                    <Skeleton height={12} width={80} mb={8} />
                    <Skeleton height={24} width={60} />
                  </Paper>
                ))}
              </SimpleGrid>
              <Skeleton height={180} radius="md" mt="md" />
            </Stack>
          ) : !stats?.costTotals ? (
            <Text size="sm" c="dimmed" ta="center" py="xl">
              No statistics available.
            </Text>
          ) : (
            <Stack gap={0}>
              {/* Summary stat cards with icons */}
              <SimpleGrid cols={3} spacing="sm">
                <Paper p="md" radius="md" withBorder>
                  <Group gap={4} mb={6}>
                    <IconCoin size={12} color="var(--mantine-color-dimmed)" />
                    <Text size="11px" c="dimmed" tt="uppercase" style={{ letterSpacing: 0.4 }}>
                      Total Cost
                    </Text>
                  </Group>
                  <Text size="22px" fw={700} lh={1.1}>
                    {formatCostCents(stats.costTotals.totalCostCents)}
                  </Text>
                </Paper>
                <Paper p="md" radius="md" withBorder>
                  <Group gap={4} mb={6}>
                    <IconChartBar size={12} color="var(--mantine-color-dimmed)" />
                    <Text size="11px" c="dimmed" tt="uppercase" style={{ letterSpacing: 0.4 }}>
                      Total Tokens
                    </Text>
                  </Group>
                  <Text size="22px" fw={700} lh={1.1}>
                    {formatTokens(stats.tokenTotals.totalTokens)}
                  </Text>
                </Paper>
                <Paper p="md" radius="md" withBorder>
                  <Group gap={4} mb={6}>
                    <IconClock size={12} color="var(--mantine-color-dimmed)" />
                    <Text size="11px" c="dimmed" tt="uppercase" style={{ letterSpacing: 0.4 }}>
                      Total Run Time
                    </Text>
                  </Group>
                  <Text size="22px" fw={700} lh={1.1}>
                    {formatDuration(stats.timeTotals.totalDurationSeconds)}
                  </Text>
                </Paper>
              </SimpleGrid>

              {/* Workflow breakdown with chart + table */}
              {stats.workflowBreakdowns.length > 0 && (
                <>
                  <Text size="13px" fw={600} c="dimmed" tt="uppercase" style={{ letterSpacing: 0.5 }} mt="xl" mb="sm">
                    Breakdown by Workflow
                  </Text>
                  <Paper p="md" radius="md" withBorder>
                    <Text size="13px" fw={600} mb="md">
                      Cost per Workflow
                    </Text>
                    <Box style={{ width: '100%', height: Math.max(stats.workflowBreakdowns.length * 36, 80) }}>
                      <ResponsiveContainer width="100%" height="100%">
                        <BarChart
                          data={stats.workflowBreakdowns.map((b, i) => ({
                            name: b.workflowName.length > 20 ? b.workflowName.slice(0, 18) + '\u2026' : b.workflowName,
                            costCents: b.costCents,
                            color: CHART_COLORS[i % CHART_COLORS.length],
                          }))}
                          layout="vertical"
                          margin={{ top: 4, right: 16, bottom: 0, left: 0 }}
                        >
                          <CartesianGrid strokeDasharray="3 3" stroke="rgba(255,255,255,0.06)" horizontal={false} />
                          <XAxis
                            type="number"
                            tick={{ fontSize: 11 }}
                            tickFormatter={(v) => formatCostCents(Number(v))}
                          />
                          <YAxis type="category" dataKey="name" tick={{ fontSize: 11 }} width={110} />
                          <RechartsTooltip
                            contentStyle={CHART_TOOLTIP_STYLE}
                            formatter={(v) => [formatCostCents(Number(v)), 'Cost']}
                          />
                          <Bar dataKey="costCents" radius={[0, 4, 4, 0]}>
                            {stats.workflowBreakdowns.map((_, i) => (
                              <Cell key={i} fill="var(--app-primary)" />
                            ))}
                          </Bar>
                        </BarChart>
                      </ResponsiveContainer>
                    </Box>

                    {/* Breakdown table */}
                    <Box mt="md" style={{ overflowX: 'auto' }}>
                      <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                        <thead>
                          <tr>
                            <th
                              style={{
                                textAlign: 'left',
                                fontSize: 11,
                                color: 'var(--mantine-color-dimmed)',
                                fontWeight: 600,
                                padding: '6px 8px',
                                borderBottom: '1px solid var(--app-border-default)',
                              }}
                            >
                              Workflow
                            </th>
                            <th
                              style={{
                                textAlign: 'right',
                                fontSize: 11,
                                color: 'var(--mantine-color-dimmed)',
                                fontWeight: 600,
                                padding: '6px 8px',
                                borderBottom: '1px solid var(--app-border-default)',
                              }}
                            >
                              Cost
                            </th>
                            <th
                              style={{
                                textAlign: 'right',
                                fontSize: 11,
                                color: 'var(--mantine-color-dimmed)',
                                fontWeight: 600,
                                padding: '6px 8px',
                                borderBottom: '1px solid var(--app-border-default)',
                              }}
                            >
                              Tokens
                            </th>
                            <th
                              style={{
                                textAlign: 'right',
                                fontSize: 11,
                                color: 'var(--mantine-color-dimmed)',
                                fontWeight: 600,
                                padding: '6px 8px',
                                borderBottom: '1px solid var(--app-border-default)',
                              }}
                            >
                              Run Time
                            </th>
                          </tr>
                        </thead>
                        <tbody>
                          {stats.workflowBreakdowns.map((b, i) => (
                            <tr key={b.workflowId}>
                              <td
                                style={{
                                  fontSize: 12,
                                  padding: '6px 8px',
                                  borderBottom: '1px solid var(--app-bg-elevated)',
                                }}
                              >
                                <Group gap={8} wrap="nowrap">
                                  <Box
                                    w={8}
                                    h={8}
                                    style={{
                                      borderRadius: '50%',
                                      backgroundColor: CHART_COLORS[i % CHART_COLORS.length],
                                      flexShrink: 0,
                                    }}
                                  />
                                  <Text size="xs" lineClamp={1}>
                                    {b.workflowName}
                                  </Text>
                                </Group>
                              </td>
                              <td
                                style={{
                                  textAlign: 'right',
                                  fontSize: 12,
                                  padding: '6px 8px',
                                  borderBottom: '1px solid var(--app-bg-elevated)',
                                }}
                              >
                                {formatCostCents(b.costCents)}
                              </td>
                              <td
                                style={{
                                  textAlign: 'right',
                                  fontSize: 12,
                                  padding: '6px 8px',
                                  borderBottom: '1px solid var(--app-bg-elevated)',
                                }}
                              >
                                {formatTokens(b.totalTokens)}
                              </td>
                              <td
                                style={{
                                  textAlign: 'right',
                                  fontSize: 12,
                                  padding: '6px 8px',
                                  borderBottom: '1px solid var(--app-bg-elevated)',
                                }}
                              >
                                {formatDuration(b.durationSeconds)}
                              </td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </Box>
                  </Paper>
                </>
              )}

              <TaskToolUsage toolUsage={stats.toolUsage} />

              {/* Waits with icons and duration sub-text */}
              {stats.gateStats.length > 0 && (
                <>
                  <Group gap={6} mt="xl" mb="sm">
                    <Text size="13px" fw={600} c="dimmed" tt="uppercase" style={{ letterSpacing: 0.5 }}>
                      Waits
                    </Text>
                    <Text size="11px" c="dimmed">
                      {stats.gateStats.filter((w) => w.status === 'pending').length} pending &middot;{' '}
                      {stats.gateStats.filter((w) => w.status === 'resolved').length} resolved &middot;{' '}
                      {stats.gateStats.filter((w) => w.status === 'stale').length} stale
                    </Text>
                  </Group>
                  <Paper p="md" radius="md" withBorder>
                    <Stack gap={0}>
                      {stats.gateStats.map((w, idx) => (
                        <Group
                          key={w.id}
                          gap={10}
                          align="center"
                          py={8}
                          style={
                            idx < stats.gateStats.length - 1
                              ? { borderBottom: '1px solid var(--app-bg-elevated)' }
                              : undefined
                          }
                        >
                          {w.status === 'resolved' ? (
                            <IconCircleCheck size={14} color="var(--mantine-color-green-6)" style={{ flexShrink: 0 }} />
                          ) : w.status === 'stale' ? (
                            <IconAlertCircle
                              size={14}
                              color="var(--mantine-color-orange-6)"
                              style={{ flexShrink: 0 }}
                            />
                          ) : (
                            <IconHourglass size={14} color="var(--mantine-color-yellow-6)" style={{ flexShrink: 0 }} />
                          )}
                          <Box style={{ flex: 1, minWidth: 0 }}>
                            <Text size="xs" fw={500}>
                              {w.gateType.replace(/_/g, ' ')}
                            </Text>
                            {w.durationSeconds != null && (
                              <Text size="11px" c="dimmed">
                                Resolved in {formatDuration(w.durationSeconds)}
                              </Text>
                            )}
                          </Box>
                          <Badge
                            size="xs"
                            variant="filled"
                            color={w.status === 'resolved' ? 'green' : w.status === 'stale' ? 'orange' : 'yellow'}
                            style={{ fontSize: 10, fontWeight: 600 }}
                          >
                            {w.status}
                          </Badge>
                        </Group>
                      ))}
                    </Stack>
                  </Paper>
                </>
              )}

              <Box h={16} />
            </Stack>
          )}
        </Tabs.Panel>
      </Tabs>

      <Modal opened={deleteConfirm} onClose={() => setDeleteConfirm(false)} title="Delete Task" centered size="sm">
        <Text size="sm" mb="md">
          Are you sure you want to delete &quot;{task.title}&quot;? This action cannot be undone.
        </Text>
        <Group justify="flex-end">
          <Button variant="outline" onClick={() => setDeleteConfirm(false)}>
            Cancel
          </Button>
          <Button
            color="red"
            onClick={() => {
              onDelete(task.id);
              setDeleteConfirm(false);
            }}
          >
            Delete
          </Button>
        </Group>
      </Modal>

      <Modal
        opened={commentToDelete !== null}
        onClose={() => setCommentToDelete(null)}
        title="Delete comment"
        centered
        size="sm"
      >
        <Text size="sm" mb="md">
          Are you sure you want to delete this comment? This action cannot be undone.
        </Text>
        <Group justify="flex-end">
          <Button variant="outline" onClick={() => setCommentToDelete(null)}>
            Cancel
          </Button>
          <Button color="red" loading={deletingComment} onClick={confirmDeleteComment}>
            Delete
          </Button>
        </Group>
      </Modal>

      <AssetPreviewModal
        items={previewItems}
        index={previewIndex >= 0 ? previewIndex : null}
        onIndexChange={handlePreviewIndexChange}
        onClose={closePreview}
      />
    </>
  );

  if (variant === 'page') return <Box className={styles.taskPage}>{body}</Box>;

  return (
    <Drawer
      opened={!!task}
      onClose={requestClose}
      position="right"
      size={wide ? DRAWER_SIZE_WIDE : DRAWER_SIZE}
      withCloseButton={false}
      padding={0}
      styles={{
        content: { display: 'flex', flexDirection: 'column', overflow: 'hidden' },
        body: { flex: 1, display: 'flex', flexDirection: 'column', overflow: 'hidden' },
      }}
    >
      {body}
    </Drawer>
  );
}
