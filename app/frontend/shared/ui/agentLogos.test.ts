import { describe, expect, it } from 'vitest';

import { agentLogoSrc } from './agentLogos';
import { AGENT_TYPES, RETIRED_AGENT_TYPES } from './agentRuntimes';

describe('agentLogoSrc', () => {
  it('gives every runtime its own logo, retired ones included', () => {
    const types = [...AGENT_TYPES, ...RETIRED_AGENT_TYPES];
    const sources = types.map((type) => agentLogoSrc(type));

    expect(sources.filter((src) => !src)).toEqual([]);
    expect(new Set(sources).size).toBe(types.length);
  });

  it('has no logo for an agent type outside the registry', () => {
    expect(agentLogoSrc('unknown_cli')).toBeUndefined();
    expect(agentLogoSrc(null)).toBeUndefined();
  });
});
