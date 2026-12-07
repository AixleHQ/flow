// Task budget limits are stored as seconds, cents, tokens and runs (docs/design/task-budgets.md).
// People type minutes and dollars, so the inputs convert at the edge.

export type BudgetMeasure = 'time' | 'cost' | 'tokens' | 'runs';

export type BudgetLimits = Record<BudgetMeasure, number | null>;

export type BudgetInputs = Record<BudgetMeasure, string>;

export const BUDGET_MEASURES: BudgetMeasure[] = ['time', 'cost', 'tokens', 'runs'];

const FACTOR: Record<BudgetMeasure, number> = { time: 60, cost: 100, tokens: 1, runs: 1 };

export const BUDGET_INPUT_LABELS: Record<BudgetMeasure, string> = {
  time: 'Time (minutes)',
  cost: 'Cost ($)',
  tokens: 'Tokens',
  runs: 'Runs',
};

export function limitToInput(measure: BudgetMeasure, value: number | null | undefined): string {
  return value == null ? '' : String(value / FACTOR[measure]);
}

// An empty or invalid entry means no limit.
export function inputToLimit(measure: BudgetMeasure, text: string): number | null {
  const number = Number(text.trim());
  if (!text.trim() || !Number.isFinite(number) || number <= 0) return null;
  const value = Math.round(number * FACTOR[measure]);
  return value > 0 ? value : null;
}

export function limitsToInputs(limits: BudgetLimits | null | undefined): BudgetInputs {
  return {
    time: limitToInput('time', limits?.time),
    cost: limitToInput('cost', limits?.cost),
    tokens: limitToInput('tokens', limits?.tokens),
    runs: limitToInput('runs', limits?.runs),
  };
}

export function inputsToLimits(inputs: BudgetInputs): BudgetLimits {
  return {
    time: inputToLimit('time', inputs.time),
    cost: inputToLimit('cost', inputs.cost),
    tokens: inputToLimit('tokens', inputs.tokens),
    runs: inputToLimit('runs', inputs.runs),
  };
}

const SUMMARY_PARTS: Record<BudgetMeasure, (input: string) => string> = {
  time: (v) => `Time ${v} min`,
  cost: (v) => `Cost $${v}`,
  tokens: (v) => `Tokens ${v}`,
  runs: (v) => `Runs ${v}`,
};

// "No budget", or "Time 30 min, Runs 3".
export function summarizeInputs(inputs: BudgetInputs): string {
  const parts = BUDGET_MEASURES.filter((measure) => inputToLimit(measure, inputs[measure]) != null).map((measure) =>
    SUMMARY_PARTS[measure](inputs[measure]),
  );
  return parts.length ? parts.join(', ') : 'No budget';
}
