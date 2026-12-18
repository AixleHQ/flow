import { describe, expect, it } from 'vitest';

import { boardNames, columnPlace, columnSelectData, groupOfColumn } from './columnGroups';
import type { ColumnGroup } from './types';

const dev = { key: 'DEV', name: 'Dev' };
const qa = { key: 'QA', name: 'QA' };

const groups: ColumnGroup[] = [
  {
    board: dev,
    columns: [
      { id: 1, name: 'Code review' },
      { id: 2, name: 'Ready for QA' },
    ],
  },
  { board: qa, columns: [{ id: 3, name: 'Testing' }] },
  { board: null, columns: [{ id: 4, name: 'Icebox' }] },
];

describe('columnSelectData', () => {
  it('heads each board’s columns with its name, and the columns on no board last', () => {
    expect(columnSelectData(groups, true)).toEqual([
      {
        group: 'Dev',
        items: [
          { value: '1', label: 'Code review' },
          { value: '2', label: 'Ready for QA' },
        ],
      },
      { group: 'QA', items: [{ value: '3', label: 'Testing' }] },
      { group: 'Not on any board', items: [{ value: '4', label: 'Icebox' }] },
    ]);
  });

  it('lists the columns bare while the project has one board', () => {
    expect(columnSelectData(groups.slice(0, 1), false)).toEqual([
      { value: '1', label: 'Code review' },
      { value: '2', label: 'Ready for QA' },
    ]);
  });
});

describe('groupOfColumn', () => {
  it('finds the group that lists a column, or nothing for one the groups do not hold', () => {
    expect(groupOfColumn(groups, 3)?.board).toEqual(qa);
    expect(groupOfColumn(groups, 4)?.board).toBeNull();
    expect(groupOfColumn(groups, 99)).toBeUndefined();
  });
});

describe('where a column is', () => {
  it('names every board that holds it, or says it is on none', () => {
    expect(columnPlace([dev, qa], 'Ready for QA')).toBe('Dev, QA › Ready for QA');
    expect(columnPlace([], 'Icebox')).toBe('Not on any board › Icebox');
    expect(boardNames([qa])).toBe('QA');
    expect(boardNames([])).toBe('Not on any board');
  });
});
