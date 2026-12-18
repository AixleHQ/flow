import { ActionIcon, Anchor, Tooltip, UnstyledButton } from '@mantine/core';
import { IconPin, IconSettings } from '@tabler/icons-react';

import styles from './ColumnMap.module.css';
import { columnsSummary, offScreenDots, tasksText, type MapGeometry } from './mapModel';
import type { MapBoard } from './types';

const CHAR_WIDTH = 6;

interface Dot {
  columnId: number;
  name: string;
  index: number;
  position: number;
}

interface BoardRowProps {
  board: MapBoard;
  dots: Dot[];
  geometry: MapGeometry;
  highlighted: boolean;
  pinned: boolean;
  highlightedColumnId: number | null;
  canExecute: boolean;
  visible: { left: number; right: number } | null;
  onHover: (boardId: number | null) => void;
  onTogglePin: (boardId: number) => void;
  onOpen: (board: MapBoard, columnId?: number) => void;
  onOpenSettings: (board: MapBoard) => void;
  onScrollTo: (x: number) => void;
}

export function BoardRow({
  board,
  dots,
  geometry,
  highlighted,
  pinned,
  highlightedColumnId,
  canExecute,
  visible,
  onHover,
  onTogglePin,
  onOpen,
  onOpenSettings,
  onScrollTo,
}: BoardRowProps) {
  const names = dots.map((dot) => dot.name);
  const ordered = dots.map((dot) => `${dot.position} ${dot.name}`).join(' · ');
  const { shown, more } = columnsSummary(names, Math.floor((geometry.labelWidth - 30) / CHAR_WIDTH));

  const { left: offLeft, right: offRight } = visible
    ? offScreenDots(
        dots.map((dot) => ({ ...dot, x: geometry.cx(dot.index) })),
        visible,
      )
    : { left: [], right: [] };

  return (
    <div
      role="row"
      className={styles.row}
      data-highlighted={highlighted || undefined}
      data-pinned={pinned || undefined}
      onMouseEnter={() => onHover(board.id)}
      onMouseLeave={() => onHover(null)}
    >
      <div role="rowheader" className={styles.label} style={{ width: geometry.labelWidth }}>
        <UnstyledButton
          className={styles.pinButton}
          data-map-pin
          aria-pressed={pinned}
          aria-label={`${board.name} (${board.key}): ${ordered || 'no columns'}. Keep highlighted.`}
          onClick={() => onTogglePin(board.id)}
        >
          <span className={styles.labelTop}>
            <span className={styles.boardName}>{board.name}</span>
            <span className={styles.keyChip}>{board.key}</span>
            {pinned && <IconPin size={11} className={styles.pinIcon} aria-hidden="true" />}
          </span>
          <Tooltip label={names.join(' · ') || 'No columns'} multiline maw={320} openDelay={300}>
            <span className={styles.columnsText}>
              <span className={styles.columnsShown}>{shown}</span>
              {more > 0 && <span className={styles.columnsMore}>+{more}</span>}
            </span>
          </Tooltip>
        </UnstyledButton>
        <span className={styles.labelBottom}>
          <span>{tasksText(board.tasksCount)}</span>
          {canExecute && (
            <Tooltip label="Board settings">
              <ActionIcon
                variant="subtle"
                color="gray"
                size={18}
                aria-label={`Board settings for ${board.name}`}
                onClick={() => onOpenSettings(board)}
              >
                <IconSettings size={13} />
              </ActionIcon>
            </Tooltip>
          )}
          <Anchor component="button" type="button" size="xs" onClick={() => onOpen(board)}>
            Open board
          </Anchor>
        </span>
      </div>
      <div
        role="cell"
        className={styles.cells}
        style={{
          width: geometry.contentWidth,
          backgroundSize: `${geometry.nodeWidth + geometry.gap}px 100%`,
          backgroundPosition: `${geometry.pad + geometry.nodeWidth / 2}px 0`,
        }}
      >
        {dots.map((dot) => {
          const text = `${dot.name} · column ${dot.position} on ${board.name}. Click to open ${board.name}.`;
          return (
            <Tooltip key={dot.columnId} label={text}>
              <UnstyledButton
                className={styles.dot}
                style={{ left: geometry.cx(dot.index) }}
                data-highlighted={highlightedColumnId === dot.columnId || undefined}
                aria-label={`${dot.name}, column ${dot.position} on ${board.name}. Open ${board.name}.`}
                onClick={() => onOpen(board, dot.columnId)}
              >
                {dot.position}
              </UnstyledButton>
            </Tooltip>
          );
        })}
        {visible && offLeft.length > 0 && (
          <EdgeMarker
            side="left"
            dot={offLeft[0]}
            more={offLeft.length - 1}
            board={board}
            x={visible.left + 6}
            onClick={() => onScrollTo(geometry.cx(offLeft[0].index))}
          />
        )}
        {visible && offRight.length > 0 && (
          <EdgeMarker
            side="right"
            dot={offRight[0]}
            more={offRight.length - 1}
            board={board}
            x={visible.right - 6}
            onClick={() => onScrollTo(geometry.cx(offRight[0].index))}
          />
        )}
      </div>
    </div>
  );
}

function EdgeMarker({
  side,
  dot,
  more,
  board,
  x,
  onClick,
}: {
  side: 'left' | 'right';
  dot: Dot;
  more: number;
  board: MapBoard;
  x: number;
  onClick: () => void;
}) {
  const number = <span className={styles.edgeNumber}>{dot.position}</span>;
  const extra = more > 0 && <span className={styles.edgeMore}>+{more}</span>;
  return (
    <UnstyledButton
      className={styles.edgeMarker}
      data-side={side}
      style={{ left: x }}
      aria-label={`Scroll to ${dot.name}, column ${dot.position} on ${board.name}${more > 0 ? `. ${more} more off screen to the ${side}` : ''}`}
      onClick={onClick}
    >
      {side === 'left' ? (
        <>
          ◀ {number} <span>{dot.name}</span> {extra}
        </>
      ) : (
        <>
          <span>{dot.name}</span> {number} {extra} ▶
        </>
      )}
    </UnstyledButton>
  );
}
