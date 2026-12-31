import { describe, expect, it } from 'vitest';

import { NO_FILTERS } from './filters';
import { DEFAULT_SORT, defaultCustomRange, searchOfView, viewFromSearch, type DashboardView } from './urlState';

const today = '2026-10-16';
const DEFAULT_VIEW: DashboardView = {
  grain: 'week',
  period: null,
  custom: defaultCustomRange(today),
  compareWith: 'previous',
  filters: NO_FILTERS,
  sort: DEFAULT_SORT,
};

describe('dashboard URL state', () => {
  it('reads back every period, comparison, filter and sort it writes', () => {
    const view: DashboardView = {
      grain: 'month',
      period: '2026-09',
      custom: DEFAULT_VIEW.custom,
      compareWith: { start: '2026-07-01' },
      filters: {
        query: 'acme & co',
        segments: ['internal', 'partner'],
        statuses: ['trial_active', 'canceled'],
        types: ['managed'],
        methods: ['saas_stripe', 'none'],
        channels: ['direct', 'Northwind & Partners'],
        createdFrom: '2026-01-01',
        createdTo: '2026-06-30',
      },
      sort: { key: 'createdAt', direction: 'descending' },
    };

    expect(viewFromSearch(searchOfView(view), today)).toEqual(view);
  });

  it('reads back any agency name as a channel, once', () => {
    const search = '?channel=Northwind+Partners&channel=Northwind+Partners&channel=';
    expect(viewFromSearch(search, today).filters.channels).toEqual(['Northwind Partners']);
    expect(viewFromSearch('?sort=channel.desc', today).sort).toEqual({ key: 'channel', direction: 'descending' });
  });

  it('names the sort by its column and direction', () => {
    expect(searchOfView({ ...DEFAULT_VIEW, sort: { key: 'p95WaitSeconds', direction: 'descending' } })).toBe(
      '?sort=p95WaitSeconds.desc',
    );
    expect(searchOfView({ ...DEFAULT_VIEW, sort: { key: 'name', direction: 'descending' } })).toBe('?sort=name.desc');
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

  it('names the week before only for a single day, which alone can be compared with it', () => {
    const day: DashboardView = { ...DEFAULT_VIEW, grain: 'day', compareWith: 'lastWeek' };

    expect(searchOfView(day)).toBe('?grain=day&compare=last_week');
    expect(viewFromSearch('?grain=day&compare=last_week', today)).toEqual(day);
    expect(searchOfView({ ...day, grain: 'week' })).toBe('');
    expect(viewFromSearch('?compare=last_week', today)).toEqual(DEFAULT_VIEW);
  });

  it('names the segments only when they differ from the default, and says so when they are cleared', () => {
    const customers: DashboardView = { ...DEFAULT_VIEW, filters: { ...NO_FILTERS, segments: ['customer'] } };
    const everyone: DashboardView = { ...DEFAULT_VIEW, filters: NO_FILTERS };
    const partners: DashboardView = { ...DEFAULT_VIEW, filters: { ...NO_FILTERS, segments: ['partner'] } };

    expect(searchOfView(customers, ['customer'])).toBe('');
    expect(viewFromSearch('', today, ['customer'])).toEqual(customers);
    expect(searchOfView(everyone, ['customer'])).toBe('?segment=all');
    expect(viewFromSearch('?segment=all', today, ['customer'])).toEqual(everyone);
    expect(searchOfView(partners, ['customer'])).toBe('?segment=partner');
    expect(viewFromSearch('?segment=partner&segment=vip', today, ['customer'])).toEqual(partners);
    expect(viewFromSearch('?segment=vip', today, ['customer'])).toEqual(customers);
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
    for (const sort of ['revenue.desc', 'createdAt', 'createdAt.up', 'name.toString', 'name.__proto__']) {
      expect(viewFromSearch(`?sort=${sort}`, today).sort).toEqual(DEFAULT_SORT);
    }
    for (const compare of ['yesterday', '2026-13-40', '']) {
      expect(viewFromSearch(`?compare=${compare}`, today).compareWith).toBe('previous');
    }
  });
});
