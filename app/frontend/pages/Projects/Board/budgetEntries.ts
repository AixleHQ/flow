import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { BUDGET_MEASURES, type BudgetMeasure } from 'shared/lib/budget';
import { formatElapsedSeconds } from 'shared/lib/formatElapsedTime';
import { formatCostCents, formatTokens } from 'shared/lib/formatUsage';

export type BudgetEntry = {
  workflowId: number | null;
  measure: BudgetMeasure;
  limit: number;
  spent: number;
  usedUp: boolean;
  ratio: number;
};

// The task's value, else the default for the same workflow, unless the task has no limit for the
// measure. The launch check applies the same rule in Ruby (TaskBudgets::Gate.effective_limit); both
// run the cases of test/taskBudgetCases.json.
export function effectiveLimit(
  row: TaskBudget | null | undefined,
  defaultRow: TaskBudgetDefault | null | undefined,
  measure: BudgetMeasure,
): number | null {
  if (row?.[`${measure}Unlimited`]) return null;
  return row?.[`${measure}Budget`] ?? defaultRow?.[`${measure}Budget`] ?? null;
}

// The scopes a task's budget can touch: the whole task (null) first, then each workflow that has a
// row of the task's or a default.
export function budgetScopes(
  taskBudgets: TaskBudget[] | undefined,
  defaults: TaskBudgetDefault[] | undefined,
): (number | null)[] {
  const ids = [...(taskBudgets ?? []), ...(defaults ?? [])].map((row) => row.workflowId);
  return [null, ...new Set(ids.filter((id): id is number => id != null))];
}

// One entry per scope (the whole task first, then each workflow) and measure with a limit in
// effect. A measure with no limit, or with "no limit for this task", has no entry.
export function budgetEntries(
  taskBudgets: TaskBudget[] | undefined,
  defaults: TaskBudgetDefault[] | undefined,
): BudgetEntry[] {
  const rows = new Map((taskBudgets ?? []).map((row) => [row.workflowId, row]));
  const defaultRows = new Map((defaults ?? []).map((row) => [row.workflowId, row]));

  return budgetScopes(taskBudgets, defaults).flatMap((workflowId) =>
    BUDGET_MEASURES.flatMap((measure) => {
      const row = rows.get(workflowId);
      const limit = effectiveLimit(row, defaultRows.get(workflowId), measure);
      if (limit == null) return [];
      const spent = row?.[`${measure}Spend`] ?? 0;
      return [{ workflowId, measure, limit, spent, usedUp: spent >= limit, ratio: Math.min(spent / limit, 1) }];
    }),
  );
}

// The entry nearest its limit.
export function nearestEntry(entries: BudgetEntry[]): BudgetEntry | null {
  return entries.reduce<BudgetEntry | null>(
    (nearest, entry) => (nearest == null || entry.ratio > nearest.ratio ? entry : nearest),
    null,
  );
}

const MEASURE_NOUNS: Record<BudgetMeasure, string> = { time: 'time', cost: 'cost', tokens: 'tokens', runs: 'runs' };

export function formatBudgetAmount(measure: BudgetMeasure, value: number): string {
  switch (measure) {
    case 'time':
      return formatElapsedSeconds(value);
    case 'cost':
      return formatCostCents(value);
    case 'tokens':
      return formatTokens(value);
    case 'runs':
      return value === 1 ? '1 run' : `${value} runs`;
  }
}

// "QA time", "Total runs"; the scope alone for a workflow or the whole task.
export function scopeLabel(workflowId: number | null, workflowNames: Map<number, string>): string {
  return workflowId == null ? 'Total' : (workflowNames.get(workflowId) ?? `Workflow ${workflowId}`);
}

export function entryLabel(entry: BudgetEntry, workflowNames: Map<number, string>): string {
  return `${scopeLabel(entry.workflowId, workflowNames)} ${MEASURE_NOUNS[entry.measure]}`;
}

// "25 min of 30 min" in the popup, "25 min / 30 min" in the section.
export function entryAmounts(entry: BudgetEntry, separator = ' of '): string {
  return `${formatBudgetAmount(entry.measure, entry.spent)}${separator}${formatBudgetAmount(entry.measure, entry.limit)}`;
}
