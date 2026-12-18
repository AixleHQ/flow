import { describe, expect, it } from 'vitest';

import {
  EMPTY_VIEW_FILTERS,
  boardFiltersToView,
  hasViewFilters,
  sameViewFilters,
  savedViewFilters,
  viewFiltersFromSaved,
  viewToBoardFilters,
  withoutBoardFilters,
} from './viewFilters';

describe('viewFilters', () => {
  it('saves only the filters that are set, under the saved-view keys', () => {
    expect(savedViewFilters(EMPTY_VIEW_FILTERS)).toEqual({});
    expect(hasViewFilters(EMPTY_VIEW_FILTERS)).toBe(false);

    expect(
      savedViewFilters({
        ...EMPTY_VIEW_FILTERS,
        assigneeTeamId: '7',
        epicId: '40',
        search: '  export ',
        boardIds: ['2', '1'],
        noBoard: true,
        columnIds: ['12'],
        fields: { start_date: '2026-12-01', tier_2b: '' },
        archived: 'all',
      }),
    ).toEqual({
      assignee_team_id: 7,
      epic_id: 40,
      search: 'export',
      board_ids: [1, 2],
      no_board: true,
      column_ids: [12],
      fields: { start_date: '2026-12-01' },
      archived: 'all',
    });
  });

  it('reads a saved view as the server sends it back, field keys verbatim', () => {
    const filters = viewFiltersFromSaved({
      assignee_id: 3,
      board_ids: [1],
      no_board: true,
      column_ids: [12],
      fields: { start_date: '2026-12-01', tier_2b: 'Gold' },
    });

    expect(filters).toMatchObject({
      assigneeId: '3',
      boardIds: ['1'],
      noBoard: true,
      columnIds: ['12'],
      fields: { start_date: '2026-12-01', tier_2b: 'Gold' },
      archived: 'active',
    });
    expect(viewFiltersFromSaved({ task_type: 'bug', archived: 'archived' })).toMatchObject({
      taskType: 'bug',
      archived: 'archived',
    });
  });

  it('round-trips a view through its saved form', () => {
    const filters = { ...EMPTY_VIEW_FILTERS, priority: 'high', tags: ['ui', 'api'], boardIds: ['2'] };

    expect(sameViewFilters(viewFiltersFromSaved(savedViewFilters(filters)), filters)).toBe(true);
    expect(sameViewFilters(withoutBoardFilters(filters), filters)).toBe(false);
  });

  it("maps the board's own filters both ways, Archived as every task", () => {
    const board = {
      assigneeId: '1',
      assigneeTeamId: null,
      taskType: 'bug',
      priority: null,
      tags: ['ui'],
      search: 'login',
      showArchived: true,
    };

    expect(boardFiltersToView(board)).toMatchObject({ assigneeId: '1', taskType: 'bug', archived: 'all' });
    expect(viewToBoardFilters(boardFiltersToView(board))).toEqual(board);
    expect(viewToBoardFilters({ ...EMPTY_VIEW_FILTERS, columnIds: ['12'] }).showArchived).toBe(false);
  });
});
