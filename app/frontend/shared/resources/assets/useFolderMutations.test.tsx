import { act, renderHook } from '@testing-library/react';
import { describe, expect, it } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';

import { useFolderMutations } from './useFolderMutations';

const BASE = '/api/v1/projects/7/folders';

describe('useFolderMutations', () => {
  it("shows the server's reason when a folder cannot be created", async () => {
    answerFetch({
      [`POST ${BASE}`]: jsonResponse(
        { code: 'invalid_path', message: 'Parent folder does not exist.', error: 'Parent folder does not exist.' },
        422,
      ),
    });
    const { result } = renderHook(() => useFolderMutations(BASE));

    let ok = true;
    await act(async () => {
      ok = await result.current.create('dashboard/specs');
    });

    expect(ok).toBe(false);
    expect(result.current.error).toBe('Parent folder does not exist.');
  });

  it('reports how many items a non-empty folder holds, from the answer details', async () => {
    answerFetch({
      [`DELETE ${BASE}`]: jsonResponse(
        {
          code: 'folder_not_empty',
          message: 'Folder is not empty',
          details: { itemCount: 3 },
          error: 'Folder is not empty',
          itemCount: 3,
        },
        422,
      ),
    });
    const { result } = renderHook(() => useFolderMutations(BASE));

    let outcome: { ok: boolean; itemCount?: number } = { ok: true };
    await act(async () => {
      outcome = await result.current.destroy('dashboard', false);
    });

    expect(outcome).toEqual({ ok: false, itemCount: 3 });
  });

  it('falls back to a plain sentence when the answer says nothing', async () => {
    answerFetch({ [`PATCH ${BASE}/relocate`]: jsonResponse({}, 500) });
    const { result } = renderHook(() => useFolderMutations(BASE));

    await act(async () => {
      await result.current.relocate('a', 'b');
    });

    expect(result.current.error).toBe('Failed to rename folder');
  });
});
