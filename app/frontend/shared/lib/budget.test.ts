import { describe, expect, it } from 'vitest';

import { budgetInputErrors, inputsToRow, inputToLimit, parseLimit, rowToInputs } from './budget';

describe('budget limit conversion', () => {
  it('turns minutes into seconds and dollars into cents', () => {
    expect(inputToLimit('time', '30')).toBe(1800);
    expect(inputToLimit('cost', '5.25')).toBe(525);
    expect(inputToLimit('tokens', '1000')).toBe(1000);
    expect(inputToLimit('runs', '3')).toBe(3);
  });

  it('reads a blank entry as null, so the default applies', () => {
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

  it('round-trips the fields of a stored row', () => {
    const row = { timeBudget: 1800, costBudget: 500, tokensBudget: null, runsBudget: 3 };
    expect(inputsToRow(rowToInputs(row))).toEqual(row);
    expect(rowToInputs(row).time).toBe('30');
  });

  it('reads no row as blank inputs', () => {
    expect(rowToInputs(null)).toEqual({ time: '', cost: '', tokens: '', runs: '' });
  });
});
