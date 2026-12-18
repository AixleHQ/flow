import { describe, expect, it } from 'vitest';

import { arcStrokeWidth, buildArcs, columnsSummary, layoutArcs, mapGeometry, offScreenDots } from './mapModel';
import type { MovesData } from './types';

const observed = (fromColumnId: number, toColumnId: number, count: number) => ({
  fromColumnId,
  toColumnId,
  kind: 'people' as const,
  workflowId: null,
  workflowName: null,
  count,
  recent: [],
});

describe('mapGeometry', () => {
  it('fits the nodes into the width, compact below 64px, and keeps 180px nodes with Full nodes', () => {
    expect(mapGeometry({ fullNodes: false, width: 1000, count: 5 })).toMatchObject({ nodeWidth: 159, tier: 'fit' });
    expect(mapGeometry({ fullNodes: false, width: 700, count: 12 })).toMatchObject({ nodeWidth: 40, tier: 'compact' });
    expect(mapGeometry({ fullNodes: false, width: 3000, count: 3 }).nodeWidth).toBe(180);
    expect(mapGeometry({ fullNodes: true, width: 700, count: 12 })).toMatchObject({ nodeWidth: 180, tier: 'full' });
  });

  it('never makes the fitted map wider than its width', () => {
    const geometry = mapGeometry({ fullNodes: false, width: 1000, count: 7 });

    expect(geometry.labelWidth + geometry.contentWidth).toBeLessThanOrEqual(1000);
  });
});

describe('layoutArcs', () => {
  const geometry = mapGeometry({ fullNodes: true, width: 0, count: 4 });
  const moves: MovesData = {
    days: 14,
    observed: [observed(1, 2, 3), observed(1, 4, 8), observed(3, 2, 1)],
    planned: [{ fromColumnId: 2, toColumnId: 3, outcome: 'pass', count: 1 }],
  };

  it('draws a longer span higher than the spans it covers', () => {
    const { arcs, height } = layoutArcs(buildArcs(moves, 'all', [1, 2, 3, 4]), geometry);
    const level = (key: string) => arcs.find((arc) => arc.key === key)?.level;

    expect(level('o-1-4-people-')).toBeGreaterThan(level('o-1-2-people-') ?? 0);
    expect(height).toBeGreaterThan(28);
  });

  it('spreads the ends meeting at one node over its width', () => {
    const { arcs } = layoutArcs(buildArcs(moves, 'all', [1, 2, 3, 4]), geometry);
    const leaving = arcs.filter((arc) => arc.fromId === 1).map((arc) => arc.sx);

    expect(new Set(leaving).size).toBe(2);
  });

  it('leaves out moves between columns the map does not draw', () => {
    expect(buildArcs(moves, 'all', [1, 2]).map((arc) => arc.key)).toEqual(['o-1-2-people-']);
  });
});

describe('arcStrokeWidth', () => {
  it('grows in three steps with the count; a planned arc stays thin', () => {
    const arcs = buildArcs(
      {
        days: 14,
        observed: [observed(1, 2, 4), observed(1, 2, 5), observed(2, 1, 19), observed(2, 1, 20)],
        planned: [{ fromColumnId: 1, toColumnId: 2, outcome: 'fail', count: 40 }],
      },
      'all',
      [1, 2],
    );

    expect(arcs.map(arcStrokeWidth)).toEqual([1.5, 3, 1.5, 3, 5]);
  });
});

describe('columnsSummary', () => {
  it('cuts the columns to fit and counts the rest', () => {
    expect(columnsSummary(['Backlog', 'Done'], 40)).toEqual({ shown: 'Backlog · Done', more: 0 });
    expect(columnsSummary(['Backlog', 'Done', 'Archive', 'Icebox'], 40)).toEqual({
      shown: 'Backlog · Done · Archive',
      more: 1,
    });
    expect(columnsSummary(['Backlog', 'Done', 'Archive', 'Icebox'], 16)).toEqual({ shown: 'Backlog', more: 3 });
    expect(columnsSummary([], 16)).toEqual({ shown: 'No columns', more: 0 });
  });
});

describe('offScreenDots', () => {
  const dots = [
    { name: 'Backlog', x: 100 },
    { name: 'Testing', x: 900 },
    { name: 'Done', x: 700 },
    { name: 'Review', x: 400 },
  ];

  it('finds the dots out of view on each side, nearest first, with the ones a marker covers', () => {
    const { left, right } = offScreenDots(dots, { left: 300, right: 760 });

    expect(left.map((dot) => dot.name)).toEqual(['Review', 'Backlog']);
    expect(right.map((dot) => dot.name)).toEqual(['Done', 'Testing']);
  });

  it('finds none when every dot is in view', () => {
    expect(offScreenDots(dots, { left: 0, right: 1200 })).toEqual({ left: [], right: [] });
  });
});
