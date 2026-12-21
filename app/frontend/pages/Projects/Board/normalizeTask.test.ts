import * as Sentry from '@sentry/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildBoardTask } from 'test/factories/boardTask';

import { normalizeTask, toTagList } from './normalizeTask';

vi.mock('@sentry/react', async (importOriginal) => ({
  ...(await importOriginal<typeof Sentry>()),
  captureMessage: vi.fn(),
}));

describe('toTagList', () => {
  it('keeps a list of strings', () => {
    expect(toTagList(['frontend', 'auth'])).toEqual(['frontend', 'auth']);
  });

  it('drops the items of a list that are not strings', () => {
    expect(toTagList(['frontend', null, 7, { a: 1 }, 'auth'])).toEqual(['frontend', 'auth']);
  });

  it('turns a non-empty string into one tag, commas included', () => {
    expect(toTagList('x')).toEqual(['x']);
    expect(toTagList('a, b')).toEqual(['a, b']);
  });

  it.each([[''], [null], [undefined], [42], [{ tags: ['x'] }]])('turns %j into no tags', (value) => {
    expect(toTagList(value)).toEqual([]);
  });
});

describe('normalizeTask tags', () => {
  afterEach(() => {
    vi.mocked(Sentry.captureMessage).mockClear();
  });

  it('turns string tags into a one-tag list', () => {
    expect(normalizeTask(buildBoardTask({ id: 101, tags: 'x' as never })).tags).toEqual(['x']);
  });

  it('reports tags that are not a list once per task, without the tag values', () => {
    normalizeTask(buildBoardTask({ id: 102, number: 12, tags: 'secret' as never }));
    normalizeTask(buildBoardTask({ id: 102, number: 12, tags: 'secret' as never }));
    normalizeTask(buildBoardTask({ id: 103, number: 13, tags: 5 as never }));

    expect(Sentry.captureMessage).toHaveBeenCalledTimes(2);
    expect(Sentry.captureMessage).toHaveBeenNthCalledWith(1, 'task.tags is not an array', {
      level: 'warning',
      extra: { taskId: 102, number: 12, type: 'string' },
    });
    expect(Sentry.captureMessage).toHaveBeenNthCalledWith(2, 'task.tags is not an array', {
      level: 'warning',
      extra: { taskId: 103, number: 13, type: 'number' },
    });
  });

  it('does not report a list or missing tags', () => {
    expect(normalizeTask(buildBoardTask({ id: 104, tags: ['frontend'] })).tags).toEqual(['frontend']);
    expect(normalizeTask(buildBoardTask({ id: 105, tags: null })).tags).toEqual([]);

    expect(Sentry.captureMessage).not.toHaveBeenCalled();
  });
});
