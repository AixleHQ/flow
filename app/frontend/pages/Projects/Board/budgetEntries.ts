import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { BUDGET_MEASURES, type BudgetMeasure } from 'shared/lib/budget';
import { formatElapsedSeconds } from 'shared/lib/formatElapsedTime';
import { formatCostCents, formatTokens } from 'shared/lib/formatUsage';

export type BudgetEntry = {
  workflowId: number | null;
  measure: BudgetMeasure;
  // null: no limit for this task.
  limit: number | null;
  spent: number;
  source: 'inherited' | 'overridden' | 'own' | 'unlimited';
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

function entrySource(
  row: TaskBudget | undefined,
  defaultRow: TaskBudgetDefault | undefined,
  measure: BudgetMeasure,
): BudgetEntry['source'] {
  if (row?.[`${measure}Unlimited`]) return 'unlimited';
  const own = row?.[`${measure}Budget`] != null;
  const inherited = defaultRow?.[`${measure}Budget`] != null;
  if (own && inherited) return 'overridden';
  return own ? 'own' : 'inherited';
}

// One entry per scope (the whole task first, then each workflow) and measure that has a limit
// or a "no limit for this task".
export function budgetEntries(
  taskBudgets: TaskBudget[] | undefined,
  defaults: TaskBudgetDefault[] | undefined,
): BudgetEntry[] {
  const rows = new Map((taskBudgets ?? []).map((row) => [row.workflowId, row]));
  const defaultRows = new Map((defaults ?? []).map((row) => [row.workflowId, row]));
  const scopes = [null, ...new Set([...rows.keys(), ...defaultRows.keys()].filter((id) => id != null))];

  return scopes.flatMap((workflowId) =>
    BUDGET_MEASURES.flatMap((measure) => {
      const row = rows.get(workflowId);
      const defaultRow = defaultRows.get(workflowId);
      const limit = effectiveLimit(row, defaultRow, measure);
      const unlimited = !!row?.[`${measure}Unlimited`];
      if (limit == null && !unlimited) return [];
      const spent = row?.[`${measure}Spend`] ?? 0;
      return [
        {
          workflowId,
          measure,
          limit,
          spent,
          source: entrySource(row, defaultRow, measure),
          usedUp: limit != null && spent >= limit,
          ratio: limit != null ? Math.min(spent / limit, 1) : 0,
        },
      ];
    }),
  );
}

export const limitedEntries = (entries: BudgetEntry[]) => entries.filter((entry) => entry.limit != null);

// The entry nearest its limit, among the limited ones.
export function nearestEntry(entries: BudgetEntry[]): BudgetEntry | null {
  return limitedEntries(entries).reduce<BudgetEntry | null>(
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

// "QA time", "Total runs".
export function entryLabel(entry: BudgetEntry, workflowNames: Map<number, string>): string {
  const scope =
    entry.workflowId == null ? 'Total' : (workflowNames.get(entry.workflowId) ?? `Workflow ${entry.workflowId}`);
  return `${scope} ${MEASURE_NOUNS[entry.measure]}`;
}

// "25 min of 30 min"; an entry with no limit for this task has none.
export function entryAmounts(entry: BudgetEntry): string | null {
  if (entry.limit == null) return null;
  return `${formatBudgetAmount(entry.measure, entry.spent)} of ${formatBudgetAmount(entry.measure, entry.limit)}`;
}
