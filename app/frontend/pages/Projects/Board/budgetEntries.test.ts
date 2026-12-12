import { describe, expect, it } from 'vitest';

import { buildTaskBudget, buildTaskBudgetDefault } from 'test/factories/taskBudget';
import cases from 'test/taskBudgetCases.json';
import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import {
  budgetEntries,
  effectiveLimit,
  entryAmounts,
  budgetScopes,
  entryLabel,
  formatBudgetDuration,
  limitedMeasures,
  limitedScopes,
  nearestEntry,
  type BudgetEntry,
} from './budgetEntries';

const taskRow = buildTaskBudget;
const defaultRow = buildTaskBudgetDefault;

const camel = (fields: Record<string, unknown> | null) =>
  fields &&
  Object.fromEntries(
    Object.entries(fields).map(([key, value]) => [key.replace(/_(\w)/g, (_, c) => c.toUpperCase()), value]),
  );

describe('effectiveLimit', () => {
  it.each(cases)('$name', (example) => {
    const task = example.task && taskRow(camel(example.task) as Partial<TaskBudget>);
    const fallback = example.default && defaultRow(camel(example.default) as Partial<TaskBudgetDefault>);

    expect(effectiveLimit(task, fallback, 'time')).toBe(example.limit);
  });
});

describe('budgetEntries', () => {
  it('has no entry without a limit', () => {
    expect(budgetEntries([], [])).toEqual([]);
    expect(budgetEntries([taskRow({ timeSpend: 50 })], [])).toEqual([]);
  });

  it('inherits a default and counts what the task spent', () => {
    const [entry] = budgetEntries([taskRow({ timeSpend: 600 })], [defaultRow({ timeBudget: 1800 })]);

    expect(entry).toMatchObject({ workflowId: null, measure: 'time', limit: 1800, spent: 600 });
    expect(entry.usedUp).toBe(false);
  });

  it("takes the task's own value over the default, and leaves out a measure switched off", () => {
    const entries = budgetEntries(
      [taskRow({ timeBudget: 600, costBudget: 500, runsUnlimited: true })],
      [defaultRow({ timeBudget: 1800, runsBudget: 3 })],
    );

    expect(entries.map((entry) => [entry.measure, entry.limit])).toEqual([
      ['time', 600],
      ['cost', 500],
    ]);
  });

  it('is used up when spent reaches the limit', () => {
    const entries = budgetEntries([taskRow({ runsSpend: 3 })], [defaultRow({ runsBudget: 3 })]);

    expect(entries[0]).toMatchObject({ usedUp: true, ratio: 1 });
  });

  it('lists the whole task first, then each workflow', () => {
    const entries = budgetEntries(
      [taskRow({ workflowId: 7, runsBudget: 2 })],
      [defaultRow({ runsBudget: 5 }), defaultRow({ id: 2, workflowId: 7, timeBudget: 60 })],
    );

    expect(entries.map((entry) => [entry.workflowId, entry.measure])).toEqual([
      [null, 'runs'],
      [7, 'time'],
      [7, 'runs'],
    ]);
  });

  it('names the entry nearest its limit', () => {
    const entries = budgetEntries(
      [taskRow({ timeSpend: 1500, runsSpend: 1 })],
      [defaultRow({ timeBudget: 1800, runsBudget: 5 })],
    );

    expect(nearestEntry(entries)?.measure).toBe('time');
    expect(nearestEntry([])).toBeNull();
  });
});

describe('budgetScopes', () => {
  it('lists the whole task first, then each workflow with a row or a default once', () => {
    expect(
      budgetScopes([taskRow({ workflowId: 7 })], [defaultRow({ workflowId: 7 }), defaultRow({ id: 2, workflowId: 9 })]),
    ).toEqual([null, 7, 9]);
    expect(budgetScopes(undefined, undefined)).toEqual([null]);
  });
});

describe('limitedMeasures', () => {
  it('counts a measure with its own value', () => {
    expect(limitedMeasures(taskRow({ costBudget: 500 }), undefined)).toEqual(['cost']);
  });

  it('counts a measure with only a default value', () => {
    expect(limitedMeasures(undefined, defaultRow({ runsBudget: 5 }))).toEqual(['runs']);
    expect(limitedMeasures(taskRow(), defaultRow({ timeBudget: 60, tokensBudget: 100 }))).toEqual(['time', 'tokens']);
  });

  it('counts a no-limit of the task over a default', () => {
    expect(limitedMeasures(taskRow({ timeUnlimited: true }), defaultRow({ timeBudget: 60 }))).toEqual(['time']);
  });

  it('does not count "no limit" with no default and no value, nor spend alone', () => {
    expect(limitedMeasures(taskRow({ timeUnlimited: true, costSpend: 40 }), undefined)).toEqual([]);
    expect(limitedMeasures(undefined, undefined)).toEqual([]);
  });
});

describe('limitedScopes', () => {
  it('always lists the whole task', () => {
    expect(limitedScopes(undefined, undefined)).toEqual([null]);
    expect(limitedScopes([taskRow({ timeSpend: 50 })], [])).toEqual([null]);
  });

  it('lists a workflow with its own value or a default value', () => {
    expect(
      limitedScopes(
        [taskRow({ id: 2, workflowId: 7, timeBudget: 60 })],
        [defaultRow({ workflowId: 9, runsBudget: 3 })],
      ),
    ).toEqual([null, 7, 9]);
  });

  it('lists a workflow where a no-limit of the task overrides a default', () => {
    expect(
      limitedScopes(
        [taskRow({ id: 2, workflowId: 7, timeUnlimited: true })],
        [defaultRow({ workflowId: 7, timeBudget: 60 })],
      ),
    ).toEqual([null, 7]);
  });

  it('leaves out a spend-only workflow, a workflow with only "no limit", and a column-bound workflow with no limit', () => {
    expect(
      limitedScopes(
        [taskRow({ id: 2, workflowId: 7, timeSpend: 300 }), taskRow({ id: 3, workflowId: 8, costUnlimited: true })],
        [defaultRow({ workflowId: 9 })],
      ),
    ).toEqual([null]);
  });
});

describe('entry text', () => {
  const entry = (over: Partial<BudgetEntry>): BudgetEntry => ({
    workflowId: null,
    measure: 'time',
    limit: 1800,
    spent: 1500,
    usedUp: false,
    ratio: 0.8,
    ...over,
  });

  it('labels the scope and the measure', () => {
    expect(entryLabel(entry({}), new Map())).toBe('Total time');
    expect(entryLabel(entry({ workflowId: 7, measure: 'runs' }), new Map([[7, 'QA']]))).toBe('QA runs');
    expect(entryLabel(entry({ workflowId: 8 }), new Map())).toBe('Workflow 8 time');
  });

  it('shows spend and limit as absolute values', () => {
    expect(entryAmounts(entry({}))).toBe('25m / 30m');
    expect(entryAmounts(entry({ measure: 'cost', spent: 250, limit: 500 }))).toBe('$2.50 / $5.00');
    expect(entryAmounts(entry({ measure: 'runs', spent: 1, limit: 5 }))).toBe('1 run / 5 runs');
  });

  it('leaves the zero parts out of a duration', () => {
    expect(formatBudgetDuration(60)).toBe('1m');
    expect(formatBudgetDuration(65)).toBe('1m 5s');
    expect(formatBudgetDuration(5400)).toBe('1h 30m');
    expect(formatBudgetDuration(3600)).toBe('1h');
    expect(formatBudgetDuration(30)).toBe('30s');
    expect(formatBudgetDuration(0)).toBe('0s');
  });
});
