import { describe, expect, it } from 'vitest';

import { limitSummary, listedLimits, refusedByCeiling, unlimitableReason, withLimit } from './toolLimits';

describe('tool limits', () => {
  it('sets and removes one server limit without touching the others', () => {
    const limits = withLimit({ '1': ['a'] }, 2, ['b']);
    expect(limits).toEqual({ '1': ['a'], '2': ['b'] });
    expect(withLimit(limits, 1, null)).toEqual({ '2': ['b'] });
    expect(withLimit(limits, 1, [])).toEqual({ '1': [], '2': ['b'] });
  });

  it('drops the limit of a server taken off the list', () => {
    expect(listedLimits({ '1': ['a'], '2': ['b'] }, [2, 3])).toEqual({ '2': ['b'] });
  });

  it('names the tools a wider limit leaves out', () => {
    expect(refusedByCeiling(['a', 'b'], ['b', 'c'])).toEqual(['a']);
    expect(refusedByCeiling(['a'], null)).toEqual([]);
  });

  it('summarises a limit', () => {
    expect([null, [], ['a'], ['a', 'b']].map((tools) => limitSummary(tools))).toEqual([
      'Every tool',
      'No tools',
      '1 tool',
      '2 tools',
    ]);
  });

  it('says why a server off the streamable HTTP transport takes no limit', () => {
    expect(unlimitableReason({ id: 1, name: 'local', transport: 'stdio' })).toMatch(/runs inside the agent container/);
    expect(unlimitableReason({ id: 1, name: 'old', transport: 'sse' })).toMatch(/legacy SSE transport/);
    expect(unlimitableReason({ id: 1, name: 'remote', transport: 'http' })).toBeNull();
  });
});
