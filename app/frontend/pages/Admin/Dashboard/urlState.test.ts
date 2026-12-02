import { describe, expect, it } from 'vitest';

import { NO_FILTERS } from './filters';
import { defaultCustomRange, searchOfView, viewFromSearch, type DashboardView } from './urlState';

const today = '2026-10-16';
const DEFAULT_VIEW: DashboardView = {
  grain: 'week',
  period: null,
  custom: defaultCustomRange(today),
  filters: NO_FILTERS,
};

describe('dashboard URL state', () => {
  it('reads back every period and filter it writes', () => {
    const view: DashboardView = {
      grain: 'month',
      period: '2026-09',
      custom: DEFAULT_VIEW.custom,
      filters: {
        query: 'acme & co',
        statuses: ['trial_active', 'canceled'],
        types: ['managed'],
        methods: ['saas_stripe', 'none'],
        createdFrom: '2026-01-01',
        createdTo: '2026-06-30',
      },
    };

    expect(viewFromSearch(searchOfView(view), today)).toEqual(view);
  });

  it('names a custom range by its days, not by a period', () => {
    const view: DashboardView = {
      ...DEFAULT_VIEW,
      grain: 'custom',
      period: '2026-10-12',
      custom: { start: '2026-10-03', end: '2026-10-09' },
    };

    expect(searchOfView(view)).toBe('?grain=custom&start=2026-10-03&end=2026-10-09');
    expect(viewFromSearch('?grain=custom&start=2026-10-03&end=2026-10-09', today)).toEqual({ ...view, period: null });
  });

  it('leaves the query empty for the default view', () => {
    expect(searchOfView(DEFAULT_VIEW)).toBe('');
    expect(viewFromSearch('', today)).toEqual(DEFAULT_VIEW);
  });

  it('reads anything the page could not have written as its default', () => {
    expect(
      viewFromSearch(
        '?grain=year&period=last&start=soon&status=vip&status=canceled&status=canceled&type=free&billing=cash&created_from=2026-13',
        today,
      ),
    ).toEqual({ ...DEFAULT_VIEW, filters: { ...NO_FILTERS, statuses: ['canceled'] } });
  });
});
