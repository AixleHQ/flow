import { router } from '@inertiajs/react';
import { useElementSize, useMergedRef } from '@mantine/hooks';
import { useEffect, useMemo, useRef, useState } from 'react';

import type BoardColumn from 'types/generated/BoardColumn';

import { companyProjectBoardByKeyPath } from 'shared/routes';

import { ArcArea } from './ArcArea';
import { BoardRow } from './BoardRow';
import styles from './ColumnMap.module.css';
import { boardsHolding, buildArcs, homeBoard, layoutArcs, mapGeometry } from './mapModel';
import { MapNode } from './MapNode';
import { MovesList } from './MovesList';
import type { MapBoard, MoveFilter, MovesState } from './types';

const NODE_HEIGHT = 72;
const LOOSE_LINE_HEIGHT = 16;

interface ColumnMapProps {
  projectId: number;
  columns: BoardColumn[];
  boards: MapBoard[];
  recentBoardKeys: string[];
  canExecute: boolean;
  fullNodes: boolean;
  showList: boolean;
  filter: MoveFilter;
  days: number;
  moves: MovesState;
  onRetryMoves: () => void;
}

export function ColumnMap({
  projectId,
  columns,
  boards,
  recentBoardKeys,
  canExecute,
  fullNodes,
  showList,
  filter,
  days,
  moves,
  onRetryMoves,
}: ColumnMapProps) {
  const { ref: sizeRef, width } = useElementSize<HTMLDivElement>();
  const scrollRef = useRef<HTMLDivElement>(null);
  const mapRef = useMergedRef(sizeRef, scrollRef);
  const [scrollLeft, setScrollLeft] = useState(0);
  const [hoveredBoardId, setHoveredBoardId] = useState<number | null>(null);
  const [hoveredColumnId, setHoveredColumnId] = useState<number | null>(null);
  const [pinnedBoardId, setPinnedBoardId] = useState<number | null>(null);

  const geometry = useMemo(
    () => mapGeometry({ fullNodes, width, count: columns.length }),
    [fullNodes, width, columns.length],
  );
  const columnIds = useMemo(() => columns.map((column) => column.id), [columns]);
  const columnNames = useMemo(() => new Map(columns.map((column) => [column.id, column.name])), [columns]);
  const columnIndex = useMemo(() => new Map(columnIds.map((id, index) => [id, index])), [columnIds]);
  const arcs = useMemo(
    () => (moves.status === 'ready' ? buildArcs(moves.data, filter, columnIds) : []),
    [moves, filter, columnIds],
  );
  const layout = useMemo(() => layoutArcs(arcs, geometry), [arcs, geometry]);

  const pinnedBoard = boards.find((board) => board.id === pinnedBoardId) ?? null;
  const hoveredBoard = boards.find((board) => board.id === hoveredBoardId) ?? null;
  const focusBoard = hoveredBoard ?? (hoveredColumnId === null ? pinnedBoard : null);
  const focus = focusBoard ? 'board' : hoveredColumnId !== null ? 'column' : undefined;

  useEffect(() => {
    if (pinnedBoardId === null) return;
    const clearOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setPinnedBoardId(null);
    };
    const clearOnClickElsewhere = (event: MouseEvent) => {
      if (!(event.target instanceof Element && event.target.closest('[data-map-pin]'))) setPinnedBoardId(null);
    };
    document.addEventListener('keydown', clearOnEscape);
    document.addEventListener('click', clearOnClickElsewhere);
    return () => {
      document.removeEventListener('keydown', clearOnEscape);
      document.removeEventListener('click', clearOnClickElsewhere);
    };
  }, [pinnedBoardId]);

  const openBoard = (board: MapBoard, columnId?: number) =>
    router.visit(
      companyProjectBoardByKeyPath(projectId, board.key, columnId === undefined ? undefined : { column: columnId }),
    );
  const openSettings = (board: MapBoard) =>
    router.visit(companyProjectBoardByKeyPath(projectId, board.key, { settings: 1 }));

  const visibleWidth = width - geometry.labelWidth;
  const overflows = width > 0 && geometry.contentWidth > visibleWidth;
  const visible = overflows ? { left: scrollLeft, right: scrollLeft + visibleWidth } : null;
  const scrollTo = (x: number) => scrollRef.current?.scrollTo({ left: x - visibleWidth / 2, behavior: 'smooth' });

  const hasLooseColumn = columns.some((column) => boardsHolding(column.id, boards).length === 0);
  const nodeHeight = NODE_HEIGHT + (hasLooseColumn ? LOOSE_LINE_HEIGHT : 0);

  return (
    <>
      {showList && (
        <MovesList
          moves={moves}
          arcs={arcs}
          filter={filter}
          days={days}
          columnNames={columnNames}
          onRetry={onRetryMoves}
        />
      )}
      <div ref={mapRef} className={styles.scroll} onScroll={(event) => setScrollLeft(event.currentTarget.scrollLeft)}>
        <div className={styles.map} data-focus={focus}>
          <div className={styles.band}>
            <div className={styles.corner} style={{ width: geometry.labelWidth }}>
              {!showList && moves.status !== 'error' && <span className={styles.caption}>Moves · {days} days</span>}
              <div role="status" className={styles.pinHint}>
                {pinnedBoard && (
                  <>
                    <b>{pinnedBoard.name}</b> kept highlighted. Esc or click elsewhere to clear.
                  </>
                )}
              </div>
            </div>
            {showList ? (
              <div style={{ width: geometry.contentWidth }} />
            ) : (
              <ArcArea
                moves={moves}
                days={days}
                arcs={layout.arcs}
                height={layout.height}
                width={geometry.contentWidth}
                columnNames={columnNames}
                focusBoard={focusBoard}
                onRetry={onRetryMoves}
              />
            )}
          </div>

          <div className={styles.band}>
            <div className={styles.corner} style={{ width: geometry.labelWidth }}>
              <span className={styles.caption}>Columns</span>
            </div>
            <ul
              className={styles.nodes}
              aria-label="Columns"
              style={{ gap: geometry.gap, padding: `0 ${geometry.pad}px 10px`, width: geometry.contentWidth }}
            >
              {columns.map((column) => (
                <MapNode
                  key={column.id}
                  column={column}
                  holding={boardsHolding(column.id, boards)}
                  home={homeBoard(column.id, boards, recentBoardKeys)}
                  geometry={geometry}
                  height={nodeHeight}
                  highlighted={focusBoard ? focusBoard.columnIds.includes(column.id) : hoveredColumnId === column.id}
                  onOpen={openBoard}
                  onHover={setHoveredColumnId}
                />
              ))}
            </ul>
          </div>

          <div role="table" aria-label="Boards and their columns" className={styles.matrix}>
            {boards.map((board) => (
              <BoardRow
                key={board.id}
                board={board}
                dots={board.columnIds.flatMap((columnId, k) => {
                  const index = columnIndex.get(columnId);
                  return index === undefined
                    ? []
                    : [{ columnId, name: columnNames.get(columnId) ?? '', index, position: k + 1 }];
                })}
                geometry={geometry}
                highlighted={
                  focusBoard
                    ? focusBoard.id === board.id
                    : hoveredColumnId !== null && board.columnIds.includes(hoveredColumnId)
                }
                pinned={pinnedBoardId === board.id}
                highlightedColumnId={hoveredColumnId}
                canExecute={canExecute}
                visible={visible}
                onHover={setHoveredBoardId}
                onTogglePin={(id) => setPinnedBoardId((current) => (current === id ? null : id))}
                onOpen={openBoard}
                onOpenSettings={openSettings}
                onScrollTo={scrollTo}
              />
            ))}
          </div>
        </div>
      </div>
    </>
  );
}
