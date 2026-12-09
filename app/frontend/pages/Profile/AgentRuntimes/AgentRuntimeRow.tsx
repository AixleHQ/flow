import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { ActionIcon, Button, Popover, Tooltip } from '@mantine/core';
import {
  IconAlertTriangle,
  IconCircleCheck,
  IconClock,
  IconGauge,
  IconGripVertical,
  IconInfoCircle,
  IconLogin,
  IconPlayerPlay,
  IconPlugX,
  IconRefresh,
} from '@tabler/icons-react';
import type { ReactNode } from 'react';

import type { AgentCredential } from '@/types/generated';

import { AgentLogo } from 'shared/ui/sessions';
import { StatusBadge, type StatusTone } from 'shared/ui/StatusBadge';

import { AgentRuntimeDetails } from './AgentRuntimeDetails';
import classes from './AgentRuntimes.module.css';
import { actionLabel, isRunnable, runtimeStatus, STATUS_LABELS, statusLine, type RuntimeStatus } from './runtimeStatus';
import type { RuntimeAgent } from './types';
import { useHoverPopover } from './useHoverPopover';

const STATUS_BADGES: Record<RuntimeStatus, { tone: StatusTone; icon: ReactNode }> = {
  connected: { tone: 'success', icon: <IconCircleCheck size={12} aria-hidden /> },
  expiring: { tone: 'warning', icon: <IconClock size={12} aria-hidden /> },
  signin: { tone: 'danger', icon: <IconAlertTriangle size={12} aria-hidden /> },
  limit: { tone: 'danger', icon: <IconGauge size={12} aria-hidden /> },
};

interface AgentRuntimeRowProps {
  agent: RuntimeAgent;
  credential: AgentCredential;
  position: number;
  total: number;
  isFirst: boolean;
  // Only the first runtime that needs a sign-in gets the solid button, so a list of several
  // broken ones does not shout equally.
  primaryAction: boolean;
  reorderLocked: boolean;
  disconnecting: boolean;
  billing?: ReactNode;
  onSignIn: () => void;
  onConnectDesign: () => void;
  onDisconnect: () => void;
}

export function AgentRuntimeRow({
  agent,
  credential,
  position,
  total,
  isFirst,
  primaryAction,
  reorderLocked,
  disconnecting,
  billing,
  onSignIn,
  onConnectDesign,
  onDisconnect,
}: AgentRuntimeRowProps) {
  const status = runtimeStatus(credential);
  const solo = total === 1;
  const skipped = !isRunnable(status);
  const action = actionLabel(status);
  const badge = STATUS_BADGES[status];
  const details = useHoverPopover();
  const { attributes, listeners, setNodeRef, setActivatorNodeRef, transform, transition, isDragging } = useSortable({
    id: agent.type,
    disabled: solo || reorderLocked,
  });

  const rowClass = [
    classes.row,
    solo ? classes.rowSolo : classes.rowSortable,
    skipped && classes.rowSkipped,
    isDragging && classes.rowLifted,
  ]
    .filter(Boolean)
    .join(' ');
  const runsFirst = isFirst && !solo && !skipped;
  const rankClass = [classes.rank, runsFirst && classes.rankFirst, skipped && classes.rankSkipped]
    .filter(Boolean)
    .join(' ');

  const afterAction = (callback: () => void) => () => {
    details.close();
    callback();
  };

  return (
    <div
      ref={setNodeRef}
      className={rowClass}
      style={{ transform: CSS.Transform.toString(transform && { ...transform, x: 0 }), transition }}
      {...listeners}
    >
      {!solo && (
        <>
          <button
            ref={setActivatorNodeRef}
            type="button"
            className={classes.grip}
            aria-label={`Reorder ${agent.name}`}
            data-drag-handle
            {...attributes}
          >
            <IconGripVertical size={15} aria-hidden />
          </button>
          <span className={rankClass}>{position}</span>
        </>
      )}

      <span className={classes.logo}>
        <AgentLogo agentType={agent.type} size={20} />
      </span>

      <div className={classes.info}>
        <div className={classes.name}>{agent.name}</div>
        <div className={`${classes.meta} ${skipped ? classes.metaSkipped : ''}`}>
          {runsFirst && (
            <>
              <span className={classes.firstTag}>
                <IconPlayerPlay size={11} aria-hidden />
                Runs first
              </span>
              <span className={classes.firstSeparator}> · </span>
            </>
          )}
          {statusLine(credential, status)}
        </div>
        {billing && <div className={classes.billing}>{billing}</div>}
      </div>

      <div className={classes.trail}>
        <StatusBadge className={classes.chip} tone={badge.tone} leftSection={badge.icon}>
          {STATUS_LABELS[status]}
        </StatusBadge>
        {action && (
          <Button
            className={classes.action}
            size="xs"
            variant={status === 'signin' && primaryAction ? 'filled' : 'light'}
            leftSection={
              status === 'expiring' ? <IconRefresh size={13} aria-hidden /> : <IconLogin size={13} aria-hidden />
            }
            onClick={onSignIn}
          >
            {action}
          </Button>
        )}
      </div>

      <Tooltip label={`Disconnect ${agent.name}`}>
        <ActionIcon
          className={classes.disconnect}
          variant="subtle"
          color="gray"
          aria-label={`Disconnect ${agent.name}`}
          loading={disconnecting}
          onClick={onDisconnect}
        >
          <IconPlugX size={15} aria-hidden />
        </ActionIcon>
      </Tooltip>

      <Popover
        opened={details.opened}
        onChange={(next) => !next && details.close()}
        trapFocus={details.pinned}
        returnFocus
        width={300}
        position="bottom-end"
      >
        <Popover.Target>
          <ActionIcon
            className={classes.detailsButton}
            variant="subtle"
            color="gray"
            aria-label={`Connection details for ${agent.name}`}
            {...details.targetProps}
          >
            <IconInfoCircle size={15} aria-hidden />
          </ActionIcon>
        </Popover.Target>
        <Popover.Dropdown {...details.dropdownProps}>
          <AgentRuntimeDetails
            agent={agent}
            credential={credential}
            status={status}
            position={position}
            total={total}
            isFirst={isFirst}
            onSignIn={afterAction(onSignIn)}
            onConnectDesign={afterAction(onConnectDesign)}
          />
        </Popover.Dropdown>
      </Popover>
    </div>
  );
}
