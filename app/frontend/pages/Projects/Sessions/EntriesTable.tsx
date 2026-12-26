import { Link, router } from '@inertiajs/react';
import { Tooltip } from '@mantine/core';
import { IconAlertTriangle, IconCheckbox, IconChevronRight, IconExternalLink, IconLock } from '@tabler/icons-react';
import { formatDistanceToNow } from 'date-fns';
import { useCallback, useState } from 'react';

import { costColor, formatCost, formatDuration, formatTokens } from 'shared/lib/sessionFormat';
import {
  companyProjectSessionPath,
  companyProjectTaskPath,
  companyProjectWorkflowRunPath,
  userPath,
} from 'shared/routes';
import { type ListSort, SortableHeader } from 'shared/ui/list-controls';
import { AgentLogo, agentLabel, ModeTag, RestoreSessionButton, StatusTag } from 'shared/ui/sessions';

import classes from './EntriesTable.module.css';
import { entryKey, type ListEntry } from './listEntry';

// A run's session is never opened straight from the list while it is still
// being provisioned — there is nothing to show yet.
const OPENABLE_SESSION_STATES = new Set([
  'queued',
  'cancelled',
  'ready',
  'finished',
  'failed',
  'finishing',
  'suspended',
  'restored',
]);

function listNames(names: string[]): string {
  return names.length < 2 ? (names[0] ?? '') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`;
}

/** Steps that failed under `on_failure: skip`: the run still ends Completed, so the row says what it dropped. */
function FailedStepsChip({ steps }: { steps: string[] }) {
  const one = steps.length === 1;
  const label = `${steps.length} ${one ? 'step' : 'steps'} failed`;
  const detail = `${listNames(steps)} failed and ${one ? 'was' : 'were'} skipped. The run went on without ${one ? 'it' : 'them'}.`;
  return (
    <Tooltip label={`${label}. ${detail}`} multiline maw={280} withArrow>
      <span className={classes.failedChip} aria-label={`${label}: ${detail}`}>
        <IconAlertTriangle size={11} stroke={2.4} aria-hidden />
        {steps.length}
      </span>
    </Tooltip>
  );
}

function stateLabel(entry: ListEntry): string {
  if (entry.kind === 'run') {
    return (
      { completed: 'Completed', running: 'Running', failed: 'Failed', cancelled: 'Cancelled', queued: 'Queued' }[
        entry.state
      ] ?? ''
    );
  }
  return (
    {
      queued: 'Queued',
      cancelled: 'Cancelled',
      ready: 'Running',
      running: 'Starting',
      finished: 'Finished',
      failed: 'Failed',
      not_started: 'Pending',
      suspended: 'Suspended',
      restored: 'Restored',
    }[entry.state] ?? ''
  );
}

interface EntriesTableProps {
  entries: ListEntry[];
  projectId: number;
  sort: ListSort;
  onSort: (sort: ListSort) => void;
}

/** The rows of a session and run list, a run's step sessions folded under it. */
export function EntriesTable({ entries, projectId, sort, onSort }: EntriesTableProps) {
  const [expanded, setExpanded] = useState<Set<number>>(new Set());

  const toggleExpanded = useCallback((id: number) => {
    setExpanded((prev) => {
      const next = new Set(prev);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  }, []);

  return (
    <div className={classes.tableWrap}>
      <div className={classes.table}>
        <div className={classes.thead}>
          <span />
          <span>Status</span>
          <span>Name</span>
          <span>Agent</span>
          <span>User</span>
          <span className={classes.right}>
            <SortableHeader label="Tokens" field="total_tokens" sort={sort} onSort={onSort} />
          </span>
          <span className={classes.right}>
            <SortableHeader label="Cost" field="cost_cents" sort={sort} onSort={onSort} />
          </span>
          <span className={classes.right}>
            <SortableHeader label="Duration" field="duration_seconds" sort={sort} onSort={onSort} />
          </span>
          <span style={{ paddingLeft: 24 }}>
            <SortableHeader label="Started" field="created_at" sort={sort} onSort={onSort} />
          </span>
          <span />
        </div>
        {entries.map((entry) => (
          <EntryRow
            key={entryKey(entry)}
            entry={entry}
            projectId={projectId}
            expanded={expanded.has(entry.id)}
            onToggle={toggleExpanded}
          />
        ))}
      </div>
    </div>
  );
}

function EntryRow({
  entry,
  projectId,
  expanded,
  onToggle,
}: {
  entry: ListEntry;
  projectId: number;
  expanded: boolean;
  onToggle: (id: number) => void;
}) {
  const isRun = entry.kind === 'run';
  const href = isRun
    ? companyProjectWorkflowRunPath(projectId, entry.id)
    : companyProjectSessionPath(projectId, entry.id);
  const openable = isRun || (entry.viewable !== false && OPENABLE_SESSION_STATES.has(entry.state));
  const childSessions = entry.sessions ?? [];
  const finishedAt = isRun ? entry.completedAt : entry.finishedAt;
  const executionStartedAt = isRun ? entry.executionStartedAt : entry.startedAt;
  const teamName = 'teamName' in entry ? entry.teamName : null;
  const task = 'task' in entry ? entry.task : null;
  const failedSteps = 'failedSkippedSteps' in entry ? entry.failedSkippedSteps : [];

  return (
    <>
      <div
        className={openable ? classes.row : `${classes.row} ${classes.rowStatic}`}
        onClick={openable ? () => router.visit(href) : undefined}
        role={openable ? 'link' : undefined}
        tabIndex={openable ? 0 : undefined}
        onKeyDown={
          openable
            ? (e) => {
                if (e.key === 'Enter') router.visit(href);
              }
            : undefined
        }
      >
        {isRun && childSessions.length > 0 ? (
          <button
            type="button"
            className={expanded ? `${classes.caret} ${classes.caretOpen}` : classes.caret}
            aria-expanded={expanded}
            aria-label={expanded ? `Collapse ${entry.name}` : `Expand ${entry.name}`}
            onClick={(e) => {
              e.stopPropagation();
              onToggle(entry.id);
            }}
          >
            <IconChevronRight size={15} />
          </button>
        ) : (
          <span />
        )}

        <div className={classes.statusCell}>
          <StatusTag state={entry.state}>{stateLabel(entry) || undefined}</StatusTag>
          {failedSteps.length > 0 && <FailedStepsChip steps={failedSteps} />}
        </div>

        <div className={classes.name}>
          <div className={classes.nameTitle}>{entry.name}</div>
          <div className={classes.nameSub}>
            #{entry.id}
            <span className={classes.nameSubSep}>·</span>
            {isRun ? 'Run' : 'Standalone session'}
            {isRun && (
              <>
                <span className={classes.nameSubSep}>·</span>
                {entry.stepsCompleted}/{entry.stepsTotal} {entry.stepsTotal === 1 ? 'session' : 'sessions'}
              </>
            )}
            {task && (
              <>
                <span className={classes.nameSubSep}>·</span>
                <Link
                  href={companyProjectTaskPath(projectId, task.number)}
                  className={classes.taskLink}
                  aria-label={`Task #${task.number} ${task.title}`}
                  title={`#${task.number} ${task.title}`}
                  onClick={(e) => e.stopPropagation()}
                >
                  <IconCheckbox size={12} aria-hidden />#{task.number}
                  <span className={classes.taskTitle}>{task.title}</span>
                </Link>
              </>
            )}
          </div>
        </div>

        <div className={classes.agent}>
          <AgentLogo agentType={entry.agentType} size={18} />
          <span className={classes.agentLabel}>{agentLabel(entry.agentType)}</span>
          <ModeTag mode={entry.mode} />
        </div>

        <span className={classes.user}>
          {teamName && <>{teamName} → </>}
          {entry.userName && entry.userId != null ? (
            <Link href={userPath(entry.userId)} className={classes.userLink} onClick={(e) => e.stopPropagation()}>
              {entry.userName}
            </Link>
          ) : (
            // A run whose user was deleted keeps its "Deleted user" name, unlinked.
            (entry.userName ?? '—')
          )}
        </span>
        <span className={`${classes.num} ${classes.right}`}>{formatTokens(entry.totalTokens)}</span>
        <span className={`${classes.num} ${classes.right}`} style={{ color: costColor(entry.costCents) }}>
          {formatCost(entry.costCents)}
        </span>
        <span className={`${classes.num} ${classes.right}`}>
          {formatDuration(executionStartedAt, finishedAt, entry.state)}
        </span>
        <span className={classes.ago}>
          {formatDistanceToNow(new Date(entry.startedAt ?? entry.createdAt), { addSuffix: true })}
        </span>

        {!isRun && 'restorable' in entry && entry.restorable ? (
          <RestoreSessionButton sessionId={entry.id} restoreExpiresAt={entry.restoreExpiresAt} />
        ) : openable ? (
          <Tooltip label={isRun ? 'Open run' : 'Open session'}>
            <Link
              href={href}
              className={classes.link}
              aria-label={`Open ${isRun ? 'run' : 'session'} #${entry.id}`}
              onClick={(e) => e.stopPropagation()}
            >
              <IconExternalLink size={15} />
            </Link>
          </Tooltip>
        ) : (
          <Tooltip label={`${entry.userName ?? 'The owner'} keeps this session private`}>
            <span className={classes.link}>
              <IconLock size={15} aria-label={`Session #${entry.id} is private`} />
            </span>
          </Tooltip>
        )}
      </div>

      {isRun && expanded && childSessions.length > 0 && (
        <div className={classes.subRows}>
          {childSessions.map((child) => {
            const childHref = companyProjectSessionPath(projectId, child.id);
            const childOpenable = OPENABLE_SESSION_STATES.has(child.state);
            return (
              <div
                key={child.id}
                className={classes.subRow}
                onClick={childOpenable ? () => router.visit(childHref) : undefined}
              >
                <span />
                <StatusTag state={child.state}>{stateLabel(child) || undefined}</StatusTag>
                <div className={classes.name}>
                  <div className={classes.nameTitle}>{child.name}</div>
                </div>
                <div className={classes.agent}>
                  <AgentLogo agentType={child.agentType} size={16} />
                  <span className={classes.agentLabel}>{agentLabel(child.agentType)}</span>
                </div>
                <span />
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>
                  {formatTokens(child.totalTokens)}
                </span>
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>{formatCost(child.costCents)}</span>
                <span className={`${classes.num} ${classes.right} ${classes.dim}`}>
                  {formatDuration(child.startedAt, child.finishedAt, child.state)}
                </span>
                <span />
                {childOpenable ? (
                  <Link
                    href={childHref}
                    className={classes.link}
                    aria-label={`Open session #${child.id}`}
                    onClick={(e) => e.stopPropagation()}
                  >
                    <IconExternalLink size={15} />
                  </Link>
                ) : (
                  <span />
                )}
              </div>
            );
          })}
        </div>
      )}
    </>
  );
}
