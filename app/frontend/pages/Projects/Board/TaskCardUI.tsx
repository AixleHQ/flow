import { ActionIcon, Avatar, Badge, Box, Button, CopyButton, Group, Paper, Text, Tooltip } from '@mantine/core';
import {
  IconAlertCircle,
  IconArchive,
  IconBolt,
  IconCheck,
  IconCircleCheck,
  IconClock,
  IconHourglass,
  IconMessage,
  IconRefresh,
  IconUsersGroup,
  IconX,
} from '@tabler/icons-react';

import { admissionWaitCause, inLine } from 'shared/lib/launchStatus';
import { truncateText } from 'shared/lib/truncateText';

import { formatDuration } from './boardFormat';
import styles from './BoardPage.module.css';
import { BudgetBar } from './BudgetBar';
import { ciGateSummary, reviewGateSummary } from './gates';
import { RecentRunsTooltip } from './RecentRunsTooltip';
import { WORKFLOW_ACTIVE_STATES } from './taskRuns';
import { PRIORITY_COLORS, TASK_TYPE_COLORS, type Task } from './types';

const TASK_CARD_TITLE_MAX_LENGTH = 300;

function avatarInitials(name: string): string {
  return name
    .split(' ')
    .map((w) => w[0])
    .join('')
    .slice(0, 2)
    .toUpperCase();
}

export function TaskCardUI({
  task,
  href,
  onClick,
  isDragOverlay,
  onRetry,
  onTagClick,
  activeTags,
  isSelected,
  onToggleSelect,
  selectionMode,
  menu,
}: {
  task: Task;
  href?: string;
  onClick?: (t: Task) => void;
  isDragOverlay?: boolean;
  onRetry?: (task: Task) => void;
  onTagClick?: (tag: string) => void;
  activeTags?: string[];
  isSelected?: boolean;
  onToggleSelect?: (id: number, checked: boolean) => void;
  selectionMode?: boolean;
  /** The card's ⋯ menu; the selection checkbox takes its slot while tasks are being selected. */
  menu?: React.ReactNode;
}) {
  const displayTitle = truncateText(task.title, TASK_CARD_TITLE_MAX_LENGTH);
  // A card shows at most three tags. Whichever ones the board is filtered by come first, so the
  // filter that put this card on screen is always the one you can click to take it back off.
  const cardTags = (activeTags ?? []).length
    ? [...(task.tags ?? [])].sort(
        (a, b) => Number((activeTags ?? []).includes(b)) - Number((activeTags ?? []).includes(a)),
      )
    : (task.tags ?? []);
  const visibleTags = cardTags.slice(0, 3);
  const overflowCount = cardTags.length - 3;

  const ciSummary = ciGateSummary(task);
  const reviewSummary = reviewGateSummary(task);
  const latestRun = (task.recentWorkflowRuns ?? [])[0] ?? null;
  const isRunning = latestRun && WORKFLOW_ACTIVE_STATES.has(latestRun.state);
  const isQueued = latestRun?.state === 'queued';
  const isFailed = latestRun?.state === 'failed';
  const isSuccess = latestRun && (latestRun.state === 'completed' || latestRun.state === 'succeeded');

  let dotColor: string | undefined;
  let runLabel: string | undefined;
  if (isRunning && latestRun) {
    dotColor = 'var(--app-warning-fg)';
    runLabel = latestRun.state;
  } else if (isFailed) {
    dotColor = 'var(--app-danger-fg)';
    runLabel = 'failed';
  } else if (isSuccess && latestRun) {
    dotColor = 'var(--app-success-fg)';
    runLabel = latestRun.state;
  }

  const isLink = !isDragOverlay && !!href;
  const handleClick = (e: React.MouseEvent<HTMLElement>) => {
    if (e.defaultPrevented) return;
    if (!isLink) {
      onClick?.(task);
      return;
    }
    if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    onClick?.(task);
  };

  const cardClasses = [
    styles.taskCard,
    selectionMode || isSelected ? styles.taskCardSelectionMode : '',
    isSelected ? styles.taskCardSelected : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <Paper
      component={isLink ? 'a' : 'div'}
      href={isLink ? href : undefined}
      draggable={isLink ? false : undefined}
      radius="sm"
      p="xs"
      mb={8}
      withBorder
      bg="var(--app-bg-elevated)"
      onClick={handleClick}
      className={cardClasses}
      style={{
        cursor: 'pointer',
        transition: 'border-color 0.15s, background-color 0.15s',
        borderColor: 'var(--app-border-strong)',
        opacity: task.archived ? 0.6 : 1,
        display: 'block',
        color: 'inherit',
        textDecoration: 'none',
        borderRadius: 8,
        padding: '12px 13px',
      }}
      onMouseEnter={(e: React.MouseEvent<HTMLElement>) => {
        if (!isSelected) {
          (e.currentTarget as HTMLElement).style.borderColor = 'var(--mantine-color-brand-4)';
          (e.currentTarget as HTMLElement).style.backgroundColor = 'var(--app-bg-paper)';
        }
      }}
      onMouseLeave={(e: React.MouseEvent<HTMLElement>) => {
        if (!isSelected) {
          (e.currentTarget as HTMLElement).style.borderColor = 'var(--app-border-strong)';
          (e.currentTarget as HTMLElement).style.backgroundColor = 'var(--app-bg-elevated)';
        }
      }}
    >
      {/* Absolutely-positioned selection checkbox — slides in on hover or selection mode */}
      {onToggleSelect && (
        <Box
          component="button"
          role="checkbox"
          className={[styles.taskCardCheck, isSelected ? styles.taskCardCheckSelected : ''].filter(Boolean).join(' ')}
          aria-label={`Select ${task.title}`}
          aria-checked={!!isSelected}
          onPointerDown={(e: React.PointerEvent) => e.stopPropagation()}
          onClick={(e: React.MouseEvent) => {
            e.preventDefault();
            e.stopPropagation();
            onToggleSelect(task.id, !isSelected);
          }}
        >
          {isSelected && <IconCheck size={10} />}
        </Box>
      )}

      {!onToggleSelect && menu}

      {/* Title row — padding-left animates in when checkbox is shown */}
      <Group gap={8} align="flex-start" wrap="nowrap" className={styles.taskCardTop}>
        {task.priority && (
          <Tooltip label={task.priority}>
            <Box
              w={8}
              h={8}
              mt={4}
              style={{
                borderRadius: '50%',
                backgroundColor: PRIORITY_COLORS[task.priority] ?? 'var(--app-text-tertiary)',
                flexShrink: 0,
              }}
            />
          </Tooltip>
        )}
        <Tooltip
          label={task.title}
          disabled={displayTitle === task.title}
          multiline
          maw={420}
          openDelay={300}
          styles={{ tooltip: { padding: '8px 12px', lineHeight: 1.45, wordBreak: 'break-word' } }}
        >
          <Text size="sm" fw={500} lh={1.3} style={{ flex: 1, wordBreak: 'break-word', fontSize: 13 }}>
            {displayTitle}
          </Text>
        </Tooltip>
        <CopyButton value={String(task.number)}>
          {({ copied, copy }) => (
            <Tooltip label={copied ? 'Copied' : 'Copy number'} withArrow>
              <Text
                size="sm"
                c="dimmed"
                style={{ flexShrink: 0, whiteSpace: 'nowrap', fontSize: 13, cursor: 'pointer' }}
                onClick={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  copy();
                }}
              >
                #{task.number}
              </Text>
            </Tooltip>
          )}
        </CopyButton>
      </Group>

      {/* Workflow status chip — filled colored badge (AC-11). The chip names only the latest run,
          so the tooltip keeps listing every recent run as it did before the board redesign. */}
      {latestRun && dotColor && runLabel && (
        <RecentRunsTooltip runs={task.recentWorkflowRuns ?? []}>
          {isQueued && latestRun.wait ? (
            <Group gap={8} mt={6} wrap="nowrap" align="center" className={styles.queuedRun}>
              <IconClock size={14} color="var(--app-info-fg)" aria-hidden style={{ flexShrink: 0 }} />
              <Box style={{ minWidth: 0 }}>
                <Text size="xs" fw={600} c="var(--app-info-fg)">
                  Queued · {inLine(latestRun.wait)}
                </Text>
                {admissionWaitCause(latestRun.wait) && (
                  <Text size="xs" c="dimmed" lineClamp={1}>
                    {admissionWaitCause(latestRun.wait)}
                  </Text>
                )}
              </Box>
            </Group>
          ) : (
            <Group gap={4} mt={6} align="center">
              <ActionIcon size="xs" variant="subtle" color="orange" style={{ cursor: 'default', flexShrink: 0 }}>
                <IconBolt size={11} />
              </ActionIcon>
              <Badge
                size="xs"
                variant="filled"
                color={isFailed ? 'red' : isQueued ? 'blue' : isRunning ? 'orange' : 'green'}
                leftSection={
                  <Box
                    w={5}
                    h={5}
                    className={isRunning && !isQueued ? styles.workflowDotActive : undefined}
                    style={{ borderRadius: '50%', backgroundColor: 'rgba(255,255,255,0.7)', flexShrink: 0 }}
                  />
                }
                style={{ fontSize: 10, cursor: 'default', textTransform: 'uppercase', letterSpacing: 0.3 }}
              >
                {isFailed ? 'Failed' : isQueued ? 'Queued' : isRunning ? 'Running' : 'Succeeded'}
              </Badge>
            </Group>
          )}
        </RecentRunsTooltip>
      )}

      <BudgetBar task={task} />

      {/* CI chip — the card's own answer to "what is CI doing?", kept separate from the workflow
          chip above because a green run and a red CI are entirely compatible states. */}
      {ciSummary && (
        <Tooltip label={ciSummary.tooltip} multiline maw={320}>
          <Group gap={4} mt={6} align="center">
            <Badge
              size="xs"
              variant="filled"
              color={ciSummary.color}
              leftSection={
                ciSummary.label === 'CI stale' ? (
                  <IconAlertCircle size={9} />
                ) : ciSummary.label === 'CI passed' ? (
                  <IconCircleCheck size={9} />
                ) : ciSummary.label === 'CI failed' ? (
                  <IconX size={9} />
                ) : (
                  <IconHourglass size={9} />
                )
              }
              style={{ fontSize: 10, cursor: 'default', textTransform: 'uppercase', letterSpacing: 0.3 }}
            >
              {ciSummary.label}
            </Badge>
          </Group>
        </Tooltip>
      )}

      {reviewSummary && (
        <Tooltip label={reviewSummary.tooltip} multiline maw={320}>
          <Group gap={4} mt={6} align="center">
            <Badge
              size="xs"
              variant="filled"
              color="violet"
              leftSection={<IconHourglass size={9} />}
              style={{ fontSize: 10, cursor: 'default', textTransform: 'uppercase', letterSpacing: 0.3 }}
            >
              {reviewSummary.label}
            </Badge>
          </Group>
        </Tooltip>
      )}

      {/* Type chip + tags */}
      <Group gap={4} mt={6} wrap="wrap">
        {task.archived && (
          <Badge size="xs" variant="light" color="gray" leftSection={<IconArchive size={9} />} style={{ fontSize: 10 }}>
            Archived
          </Badge>
        )}
        {task.taskType && task.taskType !== 'not_specified' && (
          <Badge
            size="xs"
            variant="filled"
            style={{
              backgroundColor: TASK_TYPE_COLORS[task.taskType] ?? 'var(--app-text-tertiary)',
              color: 'var(--app-on-primary)',
              fontWeight: 600,
              fontSize: 10,
            }}
          >
            {task.taskType}
          </Badge>
        )}
        {visibleTags.map((tag) => {
          const isFiltered = (activeTags ?? []).includes(tag);
          if (!onTagClick) {
            return (
              <Badge key={tag} size="xs" variant="outline" color="gray" style={{ fontSize: 10 }}>
                {tag}
              </Badge>
            );
          }
          return (
            // A tag on a card is the shortest path to "show me the other tasks like this one", so it
            // toggles the board's tag filter. The card itself is a link and a drag handle, hence both
            // the click (open task) and the pointerdown (start drag) stop here.
            <Badge
              key={tag}
              component="button"
              type="button"
              size="xs"
              variant={isFiltered ? 'filled' : 'outline'}
              color="gray"
              aria-pressed={isFiltered}
              title={isFiltered ? `Remove tag filter ${tag}` : `Filter board by tag ${tag}`}
              onPointerDown={(e: React.PointerEvent) => e.stopPropagation()}
              onClick={(e: React.MouseEvent) => {
                e.preventDefault();
                e.stopPropagation();
                onTagClick(tag);
              }}
              style={{ fontSize: 10, cursor: 'pointer' }}
            >
              {tag}
            </Badge>
          );
        })}
        {overflowCount > 0 && (
          <Badge size="xs" variant="outline" color="gray" style={{ fontSize: 10 }}>
            +{overflowCount}
          </Badge>
        )}
      </Group>

      {/* Error message on failed cards */}
      {isFailed && latestRun?.errorMessage && (
        <Text size="xs" c="red.4" mt={4} style={{ fontSize: 11, lineHeight: 1.4 }} lineClamp={2}>
          {latestRun.errorMessage}
        </Text>
      )}

      {/* Retry button on failed cards (AC-12) */}
      {isFailed && onRetry && (
        <Box mt={6}>
          <Button
            size="compact-xs"
            variant="subtle"
            color="red"
            leftSection={<IconRefresh size={11} />}
            onClick={(e) => {
              e.preventDefault();
              e.stopPropagation();
              onRetry?.(task);
            }}
            style={{ fontSize: 11, paddingLeft: 0 }}
          >
            Retry run
          </Button>
        </Box>
      )}

      {/* Duration on succeeded cards */}
      {isSuccess && latestRun && latestRun.durationSeconds != null && (
        <Group gap={8} mt={4}>
          <Text size="xs" c="dimmed" style={{ fontSize: 11 }}>
            ⏱ {formatDuration(latestRun.durationSeconds)}
          </Text>
        </Group>
      )}

      {/* Footer: assignee + comments */}
      <Group justify="space-between" mt={6}>
        <Group gap={6}>
          {task.assigneeName && (
            <Tooltip label={task.assigneeName}>
              <Avatar
                size={20}
                radius="xl"
                color="brand"
                variant="filled"
                /* styles, not style: Mantine's placeholder span sets its own color. */
                styles={{ placeholder: { fontSize: 10, color: 'var(--app-on-primary)' } }}
              >
                {avatarInitials(task.assigneeName)}
              </Avatar>
            </Tooltip>
          )}
          {task.assigneeTeamName && (
            <Tooltip label={`Team ${task.assigneeTeamName} — each run goes to one of its members`}>
              <Group gap={4} wrap="nowrap">
                <IconUsersGroup size={14} color="var(--mantine-color-dimmed)" />
                <Text size="xs" c="dimmed" truncate maw={120}>
                  {task.assigneeTeamName}
                </Text>
              </Group>
            </Tooltip>
          )}
        </Group>
        <Group gap={6}>
          {task.childrenCount > 0 && (
            <Group gap={2}>
              <Text size="xs" c="dimmed">
                □{task.childrenCount}
              </Text>
            </Group>
          )}
          {task.commentsCount > 0 && (
            <Group gap={2}>
              <IconMessage size={12} color="var(--mantine-color-dimmed)" />
              <Text size="xs" c="dimmed">
                {task.commentsCount}
              </Text>
            </Group>
          )}
        </Group>
      </Group>
    </Paper>
  );
}
