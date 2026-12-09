import {
  type Announcements,
  closestCenter,
  DndContext,
  type DragEndEvent,
  useSensor,
  useSensors,
} from '@dnd-kit/core';
import {
  arrayMove,
  SortableContext,
  sortableKeyboardCoordinates,
  verticalListSortingStrategy,
} from '@dnd-kit/sortable';
import { Button } from '@mantine/core';
import { IconAlertTriangle, IconArrowsDown, IconCheck, IconInfoCircle, IconPlug } from '@tabler/icons-react';
import { type ReactNode, useId, useState } from 'react';

import type { AgentCredential } from '@/types/generated';

import type { AgentType } from 'shared/ui';

import { AgentRuntimeIdleRow } from './AgentRuntimeIdleRow';
import { AgentRuntimeRow } from './AgentRuntimeRow';
import classes from './AgentRuntimes.module.css';
import { CardKeyboardSensor, CardMouseSensor, CardTouchSensor } from './cardSensors';
import { isRunnable, runtimeStatus, skippedAhead, skippedSubject } from './runtimeStatus';
import type { RuntimeAgent } from './types';

const KEYBOARD_INSTRUCTIONS =
  'To reorder, press space on the handle, move with the arrow keys, then press space again to drop.';

interface AgentRuntimesListProps {
  agents: RuntimeAgent[];
  // The connected logins, in the order steps try them.
  credentials: AgentCredential[];
  firstType: string | null | undefined;
  saved: boolean;
  reordering: boolean;
  disconnecting: AgentType | null;
  billing: (type: AgentType) => ReactNode;
  onReorder: (order: AgentType[]) => void;
  onSignIn: (type: AgentType) => void;
  onConnectDesign: (type: AgentType) => void;
  onDisconnect: (credential: AgentCredential) => void;
}

export function AgentRuntimesList({
  agents,
  credentials,
  firstType,
  saved,
  reordering,
  disconnecting,
  billing,
  onReorder,
  onSignIn,
  onConnectDesign,
  onDisconnect,
}: AgentRuntimesListProps) {
  const [howtoOpen, setHowtoOpen] = useState(false);
  const howtoId = useId();
  const sensors = useSensors(
    useSensor(CardMouseSensor, { activationConstraint: { distance: 4 } }),
    // A hold, so that a swipe across the cards still scrolls the page.
    useSensor(CardTouchSensor, { activationConstraint: { delay: 250, tolerance: 5 } }),
    useSensor(CardKeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const agentOf = (type: string) => agents.find((agent) => agent.type === type);
  const order = credentials.map((credential) => credential.agentType);
  const connected = new Set<string>(order);
  const notConnected = agents.filter((agent) => !connected.has(agent.type));
  const first = credentials.find((credential) => credential.agentType === firstType);
  const skipped = skippedAhead(credentials, firstType);
  const skippedNames = skippedSubject(skipped.map((credential) => agentOf(credential.agentType)?.name ?? ''));
  const skippedForSignIn = skipped.some((credential) => runtimeStatus(credential) === 'signin');
  const restore = skippedForSignIn
    ? 'Sign in again to restore your order.'
    : `${skipped.length > 1 ? 'They are' : 'It is'} back in your order when the limit resets.`;
  const noneRunnable = credentials.length > 0 && !credentials.some((c) => isRunnable(runtimeStatus(c)));
  const firstToSignIn = credentials.find((credential) => runtimeStatus(credential) === 'signin');

  const handleDragEnd = ({ active, over }: DragEndEvent) => {
    if (!over || active.id === over.id) return;
    const next = arrayMove(order, order.indexOf(active.id as AgentType), order.indexOf(over.id as AgentType));
    onReorder(next);
  };

  const nameOf = (id: string | number) => agentOf(String(id))?.name ?? String(id);
  const positionOf = (id: string | number) => {
    return `position ${order.indexOf(String(id) as AgentType) + 1} of ${order.length}`;
  };
  const announcements: Announcements = {
    onDragStart: ({ active }) => `Picked up ${nameOf(active.id)}.`,
    onDragOver: ({ active, over }) => (over ? `${nameOf(active.id)} is now at ${positionOf(over.id)}.` : undefined),
    onDragEnd: ({ active, over }) =>
      over ? `${nameOf(active.id)} moved to ${positionOf(over.id)}.` : `${nameOf(active.id)} dropped.`,
    onDragCancel: ({ active }) => `Reordering ${nameOf(active.id)} cancelled.`,
  };

  return (
    <div className={classes.root}>
      <div className={classes.howto}>
        <IconArrowsDown size={16} className={classes.howtoIcon} aria-hidden />
        <div className={classes.howtoBody}>
          <div className={classes.howtoText}>
            Flow tries runtimes top to bottom. If one can&apos;t run, it moves to the next.
          </div>
          {howtoOpen && (
            <ul id={howtoId} className={classes.howtoMore}>
              <li>Steps that pick a specific runtime always use that runtime.</li>
              <li>Other steps start on the first runtime in this list that can run.</li>
              <li>A runtime is skipped when its sign-in has expired or its usage limit is reached.</li>
              <li>If a step stops on one runtime, Flow retries it on the next.</li>
            </ul>
          )}
        </div>
        <Button
          variant="subtle"
          size="compact-xs"
          aria-expanded={howtoOpen}
          aria-controls={howtoOpen ? howtoId : undefined}
          onClick={() => setHowtoOpen((open) => !open)}
        >
          {howtoOpen ? 'Hide' : 'How it works'}
        </Button>
      </div>

      {credentials.length === 0 && (
        <div className={classes.empty}>
          <span className={classes.emptyIcon}>
            <IconPlug size={18} aria-hidden />
          </span>
          <div>
            <div className={classes.emptyTitle}>Connect a runtime to run workflow steps</div>
            <div className={classes.emptyBody}>
              Flow needs at least one signed-in runtime. Connect more to use as fallbacks.
            </div>
          </div>
        </div>
      )}

      {credentials.length > 0 && (
        <>
          <div className={classes.sectionHead}>
            <span className={classes.sectionTitle}>Run order</span>
            <span className={classes.sectionCount}>{credentials.length} connected</span>
            {saved && (
              <span className={classes.saved} role="status">
                <IconCheck size={12} aria-hidden />
                Order saved
              </span>
            )}
          </div>

          {noneRunnable && (
            <div className={classes.notice}>
              <IconAlertTriangle size={15} className={classes.noticeIcon} aria-hidden />
              <span>
                No runtime can run right now, so steps stop on <b>{nameOf(credentials[0].agentType)}</b>. Sign in
                again, or wait for a usage limit to reset.
              </span>
            </div>
          )}

          {first && skipped.length > 0 && (
            <div className={classes.notice}>
              <IconAlertTriangle size={15} className={classes.noticeIcon} aria-hidden />
              <span>
                <b>{skippedNames.subject}</b> {skippedNames.verb} skipped, so steps start on{' '}
                <b>{nameOf(first.agentType)}</b>. {restore}
              </span>
            </div>
          )}

          <DndContext
            sensors={sensors}
            collisionDetection={closestCenter}
            onDragEnd={handleDragEnd}
            accessibility={{ announcements, screenReaderInstructions: { draggable: KEYBOARD_INSTRUCTIONS } }}
          >
            <SortableContext items={order} strategy={verticalListSortingStrategy}>
              <div className={classes.list}>
                {credentials.map((credential, index) => {
                  const agent = agentOf(credential.agentType);
                  if (!agent) return null;
                  return (
                    <AgentRuntimeRow
                      key={credential.agentType}
                      agent={agent}
                      credential={credential}
                      position={index + 1}
                      total={credentials.length}
                      isFirst={credential.agentType === firstType}
                      primaryAction={credential === firstToSignIn}
                      reorderLocked={reordering}
                      disconnecting={disconnecting === credential.agentType}
                      billing={billing(credential.agentType)}
                      onSignIn={() => onSignIn(credential.agentType)}
                      onConnectDesign={() => onConnectDesign(credential.agentType)}
                      onDisconnect={() => onDisconnect(credential)}
                    />
                  );
                })}
              </div>
            </SortableContext>
          </DndContext>

          {credentials.length === 1 && (
            <div className={classes.singleHint}>
              <IconInfoCircle size={14} aria-hidden />
              Connect another runtime so Flow has a fallback if this one can&apos;t run.
            </div>
          )}
        </>
      )}

      {notConnected.length > 0 && (
        <>
          <div className={classes.sectionHead}>
            <span className={classes.sectionTitle}>Not connected</span>
          </div>
          <div className={classes.list}>
            {notConnected.map((agent) => (
              <AgentRuntimeIdleRow
                key={agent.type}
                agent={agent}
                billing={billing(agent.type)}
                onConnect={() => onSignIn(agent.type)}
              />
            ))}
          </div>
        </>
      )}
    </div>
  );
}
