import { describe, expect, it } from 'vitest';

import registry from '../../../../config/agent_runtimes.json';

import {
  AGENT_FILTER_OPTIONS,
  AGENT_RUNTIMES,
  AGENT_SELECT_OPTIONS,
  AGENT_TYPES,
  agentIdentity,
  agentLabel,
  reasoningEffortLabel,
  RETIRED_AGENT_TYPES,
} from './agentRuntimes';

describe('AGENT_RUNTIMES', () => {
  it('lists the registry runtimes in the registry order', () => {
    expect(AGENT_TYPES).toEqual(registry.runtimes.map((runtime) => runtime.id));
  });

  it('gives every registry runtime a badge color', () => {
    const uncolored = AGENT_TYPES.filter((type) => !AGENT_RUNTIMES[type].mantineColor);

    expect(uncolored).toEqual([]);
  });

  it('labels a runtime from the registry and falls back to the raw id', () => {
    expect(agentLabel('codex')).toBe('Codex');
    expect(agentLabel('unknown_cli')).toBe('unknown_cli');
    expect(agentIdentity('unknown_cli')).toBeUndefined();
  });

  it('keeps a retired runtime recognizable in past sessions, and offers it only in their filter', () => {
    expect(RETIRED_AGENT_TYPES).toEqual(registry.retired.map((runtime) => runtime.id));
    expect(agentLabel('gemini_cli')).toBe('Gemini CLI');
    expect(agentIdentity('gemini_cli')?.mantineColor).toBe('blue');

    const gemini = { value: 'gemini_cli', label: 'Gemini CLI' };
    expect(AGENT_SELECT_OPTIONS).not.toContainEqual(gemini);
    expect(AGENT_FILTER_OPTIONS).toContainEqual(gemini);
  });
});

describe('reasoningEffortLabel', () => {
  it('names a known level and falls back to the raw word', () => {
    expect(reasoningEffortLabel('xhigh')).toBe('Extra high');
    expect(reasoningEffortLabel('turbo')).toBe('turbo');
  });
});
