import { Button, Skeleton, Tooltip } from '@mantine/core';
import { IconAlertTriangle, IconInfoCircle } from '@tabler/icons-react';
import { useId, useState } from 'react';

import { formatUiDayTime } from 'shared/lib/formatDate';

import styles from './ColumnMap.module.css';
import { arcStrokeWidth, arcText, type PlacedArc } from './mapModel';
import type { MapBoard, MovesState } from './types';

const NOTE_HEIGHT = 48;

interface ArcAreaProps {
  moves: MovesState;
  days: number;
  arcs: PlacedArc[];
  height: number;
  width: number;
  columnNames: Map<number, string>;
  focusBoard: MapBoard | null;
  onRetry: () => void;
}

function noMovesText(days: number) {
  return `No moves in the last ${days} days. Arrows appear as tasks move between columns.`;
}

export function ArcArea({ moves, days, arcs, height, width, columnNames, focusBoard, onRetry }: ArcAreaProps) {
  const markerId = `map-arrow-${useId().replace(/[^\w-]/g, '')}`;
  const [hovered, setHovered] = useState<string | null>(null);

  if (moves.status === 'loading') {
    return (
      <div className={styles.arcArea} style={{ width, height: NOTE_HEIGHT }} aria-busy="true">
        <Skeleton className={styles.areaSkeleton} height={24} radius="sm" />
      </div>
    );
  }

  if (moves.status === 'error') {
    return (
      <div className={styles.arcArea} style={{ width, height: NOTE_HEIGHT }}>
        <div className={styles.areaNote} role="alert">
          <IconAlertTriangle size={14} color="var(--app-warning-fg)" aria-hidden="true" />
          <span>Couldn&apos;t load moves.</span>
          <Button size="compact-xs" variant="default" onClick={onRetry}>
            Try again
          </Button>
        </div>
      </div>
    );
  }

  if (moves.data.observed.length === 0 && moves.data.planned.length === 0) {
    return (
      <div className={styles.arcArea} style={{ width, height: NOTE_HEIGHT }}>
        <div className={styles.areaNote}>
          <IconInfoCircle size={14} aria-hidden="true" />
          <span>{noMovesText(days)}</span>
        </div>
      </div>
    );
  }

  const holds = (columnId: number) => !!focusBoard && focusBoard.columnIds.includes(columnId);
  const marker = (arc: PlacedArc, lit: boolean) =>
    `url(#${markerId}-${lit ? 'on' : arc.planned ? 'planned' : 'observed'})`;

  return (
    <div className={styles.arcArea} style={{ width, height }}>
      <svg className={styles.arcSvg} width={width} height={height} aria-hidden="true">
        <defs>
          {(['observed', 'planned', 'on'] as const).map((kind) => (
            <marker
              key={kind}
              id={`${markerId}-${kind}`}
              viewBox="0 0 10 10"
              refX="9"
              refY="5"
              markerWidth="9"
              markerHeight="9"
              markerUnits="userSpaceOnUse"
              orient="auto"
            >
              <path
                d="M0,1 L9,5 L0,9 z"
                className={
                  kind === 'on' ? styles.markerOn : kind === 'planned' ? styles.markerPlanned : styles.markerObserved
                }
              />
            </marker>
          ))}
        </defs>
        {arcs.map((arc) => {
          const on = holds(arc.fromId) && holds(arc.toId);
          const isHovered = hovered === arc.key;
          return (
            <g key={arc.key}>
              <path
                className={styles.arc}
                d={arc.path}
                strokeWidth={arcStrokeWidth(arc)}
                markerEnd={marker(arc, on || isHovered)}
                data-planned={arc.planned || undefined}
                data-on={on || undefined}
                data-hovered={isHovered || undefined}
              />
              <path
                className={styles.arcHit}
                d={arc.path}
                onMouseEnter={() => setHovered(arc.key)}
                onMouseLeave={() => setHovered(null)}
              />
            </g>
          );
        })}
      </svg>
      {arcs.map((arc) => {
        const on = holds(arc.fromId) && holds(arc.toId);
        return (
          <Tooltip
            key={arc.key}
            opened={hovered === arc.key}
            label={<ArcTip arc={arc} days={days} columnNames={columnNames} />}
            multiline
            w={320}
            position="top"
          >
            <div
              className={styles.arcLabel}
              style={{ left: arc.labelX, top: arc.labelY }}
              data-planned={arc.planned || undefined}
              data-on={on || undefined}
              data-hovered={hovered === arc.key || undefined}
              aria-hidden="true"
              onMouseEnter={() => setHovered(arc.key)}
              onMouseLeave={() => setHovered(null)}
            >
              {arc.planned ? (
                arcText(arc)
              ) : (
                <>
                  <b>{arc.count}</b>· {arc.actor}
                </>
              )}
            </div>
          </Tooltip>
        );
      })}
    </div>
  );
}

function ArcTip({ arc, days, columnNames }: { arc: PlacedArc; days: number; columnNames: Map<number, string> }) {
  const header = `${columnNames.get(arc.fromId)} → ${columnNames.get(arc.toId)}`;
  if (arc.planned) {
    return (
      <>
        <div className={styles.tipHeader}>{header}</div>
        <div className={styles.tipRow}>
          {arc.count} waiting at an open gate · {arc.actor}
        </div>
      </>
    );
  }
  return (
    <>
      <div className={styles.tipHeader}>{header}</div>
      <div className={styles.tipRow}>
        {arc.count} move{arc.count === 1 ? '' : 's'} in the last {days} days · {arc.actor}
      </div>
      {arc.recent.map((move) => (
        <div key={`${move.number}-${move.at}`} className={styles.tipRow}>
          #{move.number} {move.title} · {move.actor ?? arc.actor} · {formatUiDayTime(move.at)}
        </div>
      ))}
    </>
  );
}
