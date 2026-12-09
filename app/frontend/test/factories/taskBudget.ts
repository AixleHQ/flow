import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

export const buildTaskBudget = (overrides: Partial<TaskBudget> = {}): TaskBudget => ({
  id: 1,
  boardTaskId: 1,
  workflowId: null,
  timeBudget: null,
  costBudget: null,
  tokensBudget: null,
  runsBudget: null,
  timeUnlimited: false,
  costUnlimited: false,
  tokensUnlimited: false,
  runsUnlimited: false,
  timeSpend: 0,
  costSpend: 0,
  tokensSpend: 0,
  runsSpend: 0,
  ...overrides,
});

export const buildTaskBudgetDefault = (overrides: Partial<TaskBudgetDefault> = {}): TaskBudgetDefault => ({
  id: 1,
  projectId: 1,
  workflowId: null,
  timeBudget: null,
  costBudget: null,
  tokensBudget: null,
  runsBudget: null,
  ...overrides,
});
