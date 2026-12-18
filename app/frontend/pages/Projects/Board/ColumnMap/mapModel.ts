import type { MapBoard, MoveFilter, MovesData, RecentMove } from './types';

export const FULL_NODE_WIDTH = 180;
const MIN_NODE_WIDTH = 40;
const COMPACT_BELOW = 64;
const NAMED_CHIP_FROM = 120;

export type NodeTier = 'full' | 'fit' | 'compact';

export interface MapGeometry {
  labelWidth: number;
  gap: number;
  pad: number;
  nodeWidth: number;
  tier: NodeTier;
  contentWidth: number;
  namedChips: boolean;
  cx: (index: number) => number;
}

/**
 * Tracks of the node row, shared by the arcs above it and the matrix dots below it. `width` is
 * the measured width of the map; 0 (not measured yet) lays the map out at full node width.
 */
export function mapGeometry({ fullNodes, width, count }: { fullNodes: boolean; width: number; count: number }) {
  const labelWidth = fullNodes ? 200 : 156;
  const gap = fullNodes ? 16 : 8;
  const pad = fullNodes ? 16 : 8;
  let nodeWidth = FULL_NODE_WIDTH;
  if (!fullNodes && width > 0 && count > 0) {
    const perTrack = Math.floor((width - labelWidth - 2 * pad + gap) / count) - gap;
    nodeWidth = Math.min(FULL_NODE_WIDTH, Math.max(MIN_NODE_WIDTH, perTrack));
  }
  const tier: NodeTier = fullNodes ? 'full' : nodeWidth < COMPACT_BELOW ? 'compact' : 'fit';
  const geometry: MapGeometry = {
    labelWidth,
    gap,
    pad,
    nodeWidth,
    tier,
    contentWidth: Math.max(0, 2 * pad + count * (nodeWidth + gap) - gap),
    namedChips: nodeWidth >= NAMED_CHIP_FROM,
    cx: (index) => pad + index * (nodeWidth + gap) + nodeWidth / 2,
  };
  return geometry;
}

export function boardsHolding(columnId: number, boards: MapBoard[]) {
  return boards.filter((board) => board.columnIds.includes(columnId));
}

export function homeBoard(columnId: number, boards: MapBoard[], recentBoardKeys: string[]) {
  const holding = boardsHolding(columnId, boards);
  for (const key of recentBoardKeys) {
    const board = holding.find((candidate) => candidate.key === key);
    if (board) return board;
  }
  return holding[0] ?? null;
}

export function tasksText(count: number) {
  return `${count} task${count === 1 ? '' : 's'}`;
}

export function columnsSummary(names: string[], maxChars: number) {
  if (names.length === 0) return { shown: 'No columns', more: 0 };
  const text = (k: number) => names.slice(0, k).join(' · ') + (names.length > k ? ` +${names.length - k}` : '');
  let k = Math.min(3, names.length);
  while (k > 1 && text(k).length > maxChars) k--;
  return { shown: names.slice(0, k).join(' · '), more: names.length - k };
}

const DOT_RADIUS = 11;
const edgeMarkerWidth = (name: string, more: number) => name.length * 6.5 + (more > 0 ? 70 : 52);

/**
 * The dots of a row out of the visible part of a scrolled map, nearest first. A dot an edge
 * marker would cover counts as out of view too.
 */
export function offScreenDots<T extends { x: number; name: string }>(
  dots: T[],
  visible: { left: number; right: number },
) {
  const byX = [...dots].sort((a, b) => a.x - b.x);
  const outside = (left: number, right: number) => ({
    left: byX.filter((dot) => dot.x < left + DOT_RADIUS).reverse(),
    right: byX.filter((dot) => dot.x > right - DOT_RADIUS),
  });
  const first = outside(visible.left, visible.right);
  return outside(
    first.left.length ? visible.left + 6 + edgeMarkerWidth(first.left[0].name, first.left.length - 1) : visible.left,
    first.right.length
      ? visible.right - 6 - edgeMarkerWidth(first.right[0].name, first.right.length - 1)
      : visible.right,
  );
}

export interface MapArc {
  key: string;
  fromId: number;
  toId: number;
  from: number;
  to: number;
  planned: boolean;
  count: number;
  /** "PR review", "people", "automation"; for a planned move "on pass" / "on fail". */
  actor: string;
  recent: RecentMove[];
}

export function arcText(arc: MapArc) {
  return arc.planned ? `${arc.count} waiting · ${arc.actor}` : `${arc.count} · ${arc.actor}`;
}

export function buildArcs(moves: MovesData, filter: MoveFilter, columnIds: number[]): MapArc[] {
  const index = new Map(columnIds.map((id, i) => [id, i]));
  const arcs: MapArc[] = [];

  for (const move of moves.observed) {
    if (filter === 'workflows' && move.kind !== 'workflow') continue;
    if (filter === 'people' && move.kind !== 'people') continue;
    const from = index.get(move.fromColumnId);
    const to = index.get(move.toColumnId);
    if (from === undefined || to === undefined) continue;
    arcs.push({
      key: `o-${move.fromColumnId}-${move.toColumnId}-${move.kind}-${move.workflowId ?? ''}`,
      fromId: move.fromColumnId,
      toId: move.toColumnId,
      from,
      to,
      planned: false,
      count: move.count,
      actor: move.kind === 'workflow' ? (move.workflowName ?? 'workflow') : move.kind,
      recent: move.recent,
    });
  }

  if (filter !== 'people') {
    for (const route of moves.planned) {
      const from = index.get(route.fromColumnId);
      const to = index.get(route.toColumnId);
      if (from === undefined || to === undefined) continue;
      arcs.push({
        key: `p-${route.fromColumnId}-${route.toColumnId}-${route.outcome}`,
        fromId: route.fromColumnId,
        toId: route.toColumnId,
        from,
        to,
        planned: true,
        count: route.count,
        actor: `on ${route.outcome}`,
        recent: [],
      });
    }
  }

  return arcs.sort((a, b) => a.from - b.from || a.to - b.to || Number(a.planned) - Number(b.planned));
}

export function arcStrokeWidth(arc: MapArc) {
  if (arc.planned || arc.count < 5) return 1.5;
  return arc.count < 20 ? 3 : 5;
}

export interface PlacedArc extends MapArc {
  sx: number;
  tx: number;
  level: number;
  labelX: number;
  labelY: number;
  path: string;
}

const ARC_BASE = 28;
const ARC_STEP = 24;
const EMPTY_AREA = 26;

const labelWidth = (arc: MapArc) => arcText(arc).length * 6 + 20;

/** An arc that spans others, or whose label would overlap a label on its level, goes a level higher. */
export function layoutArcs(arcs: MapArc[], geometry: MapGeometry) {
  const sx: number[] = [];
  const tx: number[] = [];
  const ends = new Map<number, Array<{ arc: number; source: boolean; other: number }>>();
  const addEnd = (column: number, end: { arc: number; source: boolean; other: number }) =>
    ends.set(column, [...(ends.get(column) ?? []), end]);

  arcs.forEach((arc, i) => {
    addEnd(arc.from, { arc: i, source: true, other: geometry.cx(arc.to) });
    addEnd(arc.to, { arc: i, source: false, other: geometry.cx(arc.from) });
  });

  ends.forEach((list, column) => {
    const center = geometry.cx(column);
    const half = Math.max(0, Math.min(geometry.nodeWidth / 2 - 12, 60));
    list.sort((p, q) => p.other - q.other || Number(q.source) - Number(p.source));
    list.forEach((end, k) => {
      const x = list.length === 1 ? center : center - half + (2 * half * k) / (list.length - 1);
      (end.source ? sx : tx)[end.arc] = x;
    });
  });

  const items = arcs.map((arc, i) => ({
    i,
    x1: Math.min(sx[i], tx[i]),
    x2: Math.max(sx[i], tx[i]),
    labelX: (sx[i] + tx[i]) / 2,
    width: labelWidth(arc),
    span: Math.abs(arc.to - arc.from),
    back: arc.to < arc.from ? 1 : 0,
    planned: arc.planned ? 1 : 0,
    level: 0,
  }));

  const placed: typeof items = [];
  [...items]
    .sort((p, q) => p.span - q.span || p.back - q.back || p.planned - q.planned || p.x2 - p.x1 - (q.x2 - q.x1))
    .forEach((item) => {
      let level = 0;
      for (const other of placed) {
        if (other.x1 >= item.x1 - 1 && other.x2 <= item.x2 + 1) level = Math.max(level, other.level + 1);
      }
      const collides = (candidate: number) =>
        placed.some(
          (other) =>
            other.level === candidate && Math.abs(other.labelX - item.labelX) < (other.width + item.width) / 2 + 6,
        );
      while (collides(level)) level++;
      item.level = level;
      placed.push(item);
    });

  const maxLevel = items.reduce((max, item) => Math.max(max, item.level), -1);
  const height = maxLevel < 0 ? EMPTY_AREA : ARC_BASE + maxLevel * ARC_STEP + 16;
  const base = height - 1;

  const placedArcs: PlacedArc[] = arcs.map((arc, i) => {
    const rise = ARC_BASE + items[i].level * ARC_STEP;
    const control = base - rise / 0.75;
    return {
      ...arc,
      sx: sx[i],
      tx: tx[i],
      level: items[i].level,
      labelX: items[i].labelX,
      labelY: base - rise,
      path: `M${sx[i]},${base} C${sx[i]},${control} ${tx[i]},${control} ${tx[i]},${base}`,
    };
  });

  return { arcs: placedArcs, height };
}
