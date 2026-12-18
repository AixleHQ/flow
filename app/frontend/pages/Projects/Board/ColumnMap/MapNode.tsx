import { Tooltip, UnstyledButton } from '@mantine/core';
import { IconBolt } from '@tabler/icons-react';

import type BoardColumn from 'types/generated/BoardColumn';

import styles from './ColumnMap.module.css';
import { tasksText, type MapGeometry } from './mapModel';
import type { MapBoard } from './types';

const LOOSE_TOOLTIP = 'Not on any board. Add it to a board from Board settings.';

interface MapNodeProps {
  column: BoardColumn;
  holding: MapBoard[];
  home: MapBoard | null;
  geometry: MapGeometry;
  height: number;
  highlighted: boolean;
  onOpen: (board: MapBoard, columnId: number) => void;
  onHover: (columnId: number | null) => void;
}

export function MapNode({ column, holding, home, geometry, height, highlighted, onOpen, onHover }: MapNodeProps) {
  const compact = geometry.tier === 'compact';
  const workflowName = column.workflowBinding ? (column.workflowBinding.workflowName ?? 'a workflow') : null;
  const summary = [
    column.name,
    tasksText(column.tasksCount),
    holding.length ? `on ${holding.map((board) => board.name).join(', ')}` : 'not on any board',
    ...(workflowName ? [`runs ${workflowName} on entry`] : []),
  ].join(', ');

  const body = (
    <>
      <span className={styles.nodeName}>{column.name}</span>
      <span className={styles.nodeMeta}>
        <span className={styles.count} aria-hidden="true">
          {column.tasksCount}
        </span>
        {workflowName && !compact && (
          <Tooltip label={`Runs ${workflowName} when a task enters this column.`} withArrow>
            <span className={styles.workflowChip} aria-hidden="true">
              <IconBolt size={10} />
              {geometry.namedChips && workflowName}
            </span>
          </Tooltip>
        )}
      </span>
      {!home && !compact && <span className={styles.looseLabel}>Not on any board</span>}
    </>
  );

  return (
    <li
      className={styles.node}
      style={{ width: geometry.nodeWidth, height }}
      data-tier={geometry.tier}
      data-loose={!home || undefined}
      data-highlighted={highlighted || undefined}
      onMouseEnter={() => onHover(column.id)}
      onMouseLeave={() => onHover(null)}
    >
      {home ? (
        <UnstyledButton
          className={styles.nodeBody}
          title={column.name}
          aria-label={`${summary}. Open ${home.name} at this column.`}
          onClick={() => onOpen(home, column.id)}
        >
          {body}
        </UnstyledButton>
      ) : (
        <Tooltip label={LOOSE_TOOLTIP} withArrow multiline w={220}>
          <div className={styles.nodeBody} role="group" tabIndex={0} aria-label={summary}>
            {body}
          </div>
        </Tooltip>
      )}
    </li>
  );
}
