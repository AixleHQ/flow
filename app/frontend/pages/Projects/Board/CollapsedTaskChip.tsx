import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { Box, Tooltip } from '@mantine/core';

import { formatElapsedTime } from 'shared/lib/formatElapsedTime';
import { useElapsedTimer } from 'shared/lib/hooks/useElapsedTimer';

import { CHIP_TOOLTIP_PROPS } from './chipTooltip';
import { gateCiStatus, isReviewGate } from './gates';
import { WORKFLOW_ACTIVE_STATES, workflowStatusColor } from './taskRuns';
import type { Task } from './types';

type CollapsedTaskState = {
  latestRun: Task['recentWorkflowRuns'][number] | undefined;
  pendingGates: Task['pendingGates'];
  staleGate: Task['ciGates'][number] | undefined;
};

// What state a collapsed task is in. The chip colour and the tooltip's status line both read this
// one result, so the colour and the text cannot disagree.
function collapsedTaskState(task: Task): CollapsedTaskState {
  return {
    latestRun: task.recentWorkflowRuns?.[0],
    pendingGates: task.pendingGates ?? [],
    staleGate: (task.ciGates ?? []).find((g) => gateCiStatus(g) === 'stale'),
  };
}

// Status a collapsed ticket chip advertises: the bar colour and the hover tooltip both come
// from the task state, so the folded strip still tells you which tickets are running, failed or
// waiting without unfolding the column.
function collapsedTaskStatus({ latestRun, pendingGates, staleGate }: CollapsedTaskState): {
  color: string;
  hasActiveRun: boolean;
} {
  let color = 'var(--app-text-tertiary)';
  let hasActiveRun = false;
  if (latestRun) {
    color = workflowStatusColor(latestRun.state);
    hasActiveRun = WORKFLOW_ACTIVE_STATES.has(latestRun.state);
  }
  // A pending gate outranks the run state: the ticket is parked, so it must not read as active.
  if (pendingGates.length > 0) {
    color = 'var(--app-warning-fg)';
    hasActiveRun = false;
  }
  // A stale gate outranks a pending one: nobody is going to resolve it, so it needs a human.
  if (staleGate) {
    color = 'var(--app-danger-fg)';
    hasActiveRun = false;
  }

  return { color, hasActiveRun };
}

// The status line of the tooltip. Elapsed times are measured against `now`, the tick of the
// label's timer.
function collapsedTaskStatusLine({ latestRun, pendingGates, staleGate }: CollapsedTaskState, now: number): string {
  const tooltipParts: string[] = [];
  if (latestRun) {
    if (latestRun.state === 'running' && latestRun.createdAt) {
      tooltipParts.push(`Running — ${formatElapsedTime(latestRun.createdAt, now)}`);
    } else {
      tooltipParts.push(`Status: ${latestRun.state}`);
    }
  }
  if (pendingGates.length > 0) {
    const oldestGate = pendingGates.reduce((a, b) => (a.createdAt < b.createdAt ? a : b));
    const what = pendingGates.every(isReviewGate) ? 'Waiting for review' : 'Waiting';
    tooltipParts.push(`${what} — ${formatElapsedTime(oldestGate.createdAt, now)}`);
  }
  if (staleGate) {
    tooltipParts.push(`CI stale — ${staleGate.diagnosticReason ?? 'no CI result'}`);
  }

  return tooltipParts.join(' · ');
}

// The label is mounted only while the tooltip is open, so its one-second timer runs for the
// hovered chip alone and a board with many collapsed chips does not tick for all of them.
function CollapsedTaskTooltipLabel({ task, state }: { task: Task; state: CollapsedTaskState }) {
  const now = useElapsedTimer(true);
  const statusLine = collapsedTaskStatusLine(state, now);
  // The title may be arbitrarily long, so it wraps within the bounded width and the status sits on
  // its own line after it, where a long title cannot push it out of view.
  return (
    <>
      <div style={{ overflowWrap: 'anywhere' }}>{`#${task.number} · ${task.title}`}</div>
      {statusLine && <div>{statusLine}</div>}
    </>
  );
}

// A compact, draggable stand-in for a task shown inside a collapsed column strip.
// It keeps the ticket present in the DOM as a sortable item so a drag can still be
// initiated from a collapsed source column (board requirement 3). It renders no task
// title text — only a small status bar — so a collapsed column stays lightweight and does
// not reveal card content while folded; the title and run status live in the tooltip.
// Clicking a chip opens the task detail sidebar, the same as clicking a full card in an
// expanded column. The pointer sensor only starts a drag past an 8px threshold, so a plain
// click still reaches onClick and dragging the chip out of the column is unaffected.
export function CollapsedTaskChip({ task, onClick }: { task: Task; onClick?: (t: Task) => void }) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({
    id: `task-${task.id}`,
    data: { type: 'task', task },
  });

  const style = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.4 : 1,
  };

  const state = collapsedTaskState(task);
  const { color, hasActiveRun } = collapsedTaskStatus(state);

  return (
    <Tooltip
      {...CHIP_TOOLTIP_PROPS}
      label={<CollapsedTaskTooltipLabel task={task} state={state} />}
      multiline
      maw={320}
    >
      <Box
        ref={setNodeRef}
        aria-label={`Drag ${task.title}`}
        onClick={() => onClick?.(task)}
        style={{
          ...style,
          width: 34,
          height: 16,
          borderRadius: 3,
          backgroundColor: color,
          cursor: 'grab',
          touchAction: 'none',
          flexShrink: 0,
          animation: hasActiveRun ? 'priorityBarPulse 2s ease-in-out infinite' : undefined,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
        }}
        {...attributes}
        {...listeners}
      >
        <span
          style={{
            fontSize: 9,
            fontWeight: 600,
            color: 'rgba(255,255,255,0.75)',
            lineHeight: 1,
            userSelect: 'none',
            pointerEvents: 'none',
          }}
        >
          #{task.number}
        </span>
      </Box>
    </Tooltip>
  );
}
