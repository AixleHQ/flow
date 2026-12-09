import { usePage } from '@inertiajs/react';
import { useMemo } from 'react';

import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { budgetEntries, type BudgetEntry } from './budgetEntries';
import type { Column } from './types';

type BudgetPageProps = { taskBudgetDefaults?: TaskBudgetDefault[]; columns?: Column[] };

// A task's entries from its rows and the project's default rows, both props the page already has,
// with the workflow names of the columns that bind one.
export function useBudgetEntries(taskBudgets: TaskBudget[] | undefined): {
  entries: BudgetEntry[];
  defaults: TaskBudgetDefault[];
  workflowNames: Map<number, string>;
} {
  const { taskBudgetDefaults, columns } = usePage<{ props: BudgetPageProps }>().props as unknown as BudgetPageProps;

  const entries = useMemo(() => budgetEntries(taskBudgets, taskBudgetDefaults), [taskBudgets, taskBudgetDefaults]);
  const workflowNames = useMemo(() => {
    const names = new Map<number, string>();
    (columns ?? []).forEach((column) => {
      const binding = column.workflowBinding;
      if (binding?.workflowName) names.set(binding.workflowId, binding.workflowName);
    });
    return names;
  }, [columns]);

  return { entries, defaults: taskBudgetDefaults ?? [], workflowNames };
}
