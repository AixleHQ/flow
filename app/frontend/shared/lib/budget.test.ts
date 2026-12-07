import { describe, expect, it } from 'vitest';

import { inputsToLimits, inputToLimit, limitsToInputs } from './budget';

describe('budget limit conversion', () => {
  it('turns minutes into seconds and dollars into cents', () => {
    expect(inputToLimit('time', '30')).toBe(1800);
    expect(inputToLimit('cost', '5.25')).toBe(525);
    expect(inputToLimit('tokens', '1000')).toBe(1000);
    expect(inputToLimit('runs', '3')).toBe(3);
  });

  it('reads an empty, zero or invalid entry as no limit', () => {
    expect(inputToLimit('time', '')).toBeNull();
    expect(inputToLimit('runs', '0')).toBeNull();
    expect(inputToLimit('cost', 'abc')).toBeNull();
  });

  it('round-trips the stored values', () => {
    const limits = { time: 1800, cost: 500, tokens: null, runs: 3 };
    expect(inputsToLimits(limitsToInputs(limits))).toEqual(limits);
    expect(limitsToInputs(limits).time).toBe('30');
  });
});
