import { describe, expect, it } from 'vitest';

import { budgetInputErrors, inputsToLimits, inputToLimit, limitsToInputs, parseLimit } from './budget';

describe('budget limit conversion', () => {
  it('turns minutes into seconds and dollars into cents', () => {
    expect(inputToLimit('time', '30')).toBe(1800);
    expect(inputToLimit('cost', '5.25')).toBe(525);
    expect(inputToLimit('tokens', '1000')).toBe(1000);
    expect(inputToLimit('runs', '3')).toBe(3);
  });

  it('reads a blank entry as no limit', () => {
    expect(parseLimit('time', '')).toEqual({ ok: true, limit: null });
    expect(parseLimit('runs', '   ')).toEqual({ ok: true, limit: null });
  });

  it.each([
    ['time', '0'],
    ['runs', '0'],
    ['cost', '-5'],
    ['tokens', '-1'],
    ['time', 'abc'],
    ['cost', '1e3'],
    ['cost', '5,5'],
    ['runs', '1.5'],
    ['tokens', '2.5'],
    ['cost', '0.001'],
    ['time', '0.001'],
  ] as const)('refuses %s "%s" instead of changing it', (measure, text) => {
    expect(parseLimit(measure, text).ok).toBe(false);
    expect(inputToLimit(measure, text)).toBeNull();
  });

  it('keeps supported fractions exact', () => {
    expect(parseLimit('cost', '0.07')).toEqual({ ok: true, limit: 7 });
    expect(parseLimit('time', '0.5')).toEqual({ ok: true, limit: 30 });
  });

  it('lists the error of each invalid entry', () => {
    const errors = budgetInputErrors({ time: '30', cost: 'x', tokens: '', runs: '1.5' });
    expect(Object.keys(errors)).toEqual(['cost', 'runs']);
  });

  it('round-trips the stored values', () => {
    const limits = { time: 1800, cost: 500, tokens: null, runs: 3 };
    expect(inputsToLimits(limitsToInputs(limits))).toEqual(limits);
    expect(limitsToInputs(limits).time).toBe('30');
  });
});
