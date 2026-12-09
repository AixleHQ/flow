// Task budget limits are stored as seconds, cents, tokens and runs (docs/design/task-budgets.md).
// People type minutes and dollars, so the inputs convert at the edge.

export type BudgetMeasure = 'time' | 'cost' | 'tokens' | 'runs';

export type BudgetField = `${BudgetMeasure}Budget`;

// The `<measure>Budget` fields of a budget row as stored, and of a write.
export type BudgetFields = Record<BudgetField, number | null>;

export type BudgetInputs = Record<BudgetMeasure, string>;

export const BUDGET_MEASURES: BudgetMeasure[] = ['time', 'cost', 'tokens', 'runs'];

export const budgetField = (measure: BudgetMeasure): BudgetField => `${measure}Budget`;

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

export type LimitParse = { ok: true; limit: number | null } | { ok: false; error: string };

const PLAIN_NUMBER = /^\d+(\.\d+)?$/;
const PRECISION_ERROR: Record<BudgetMeasure, string> = {
  time: 'Time can not be finer than a second',
  cost: 'Cost can not be finer than a cent',
  tokens: 'Enter a whole number of tokens',
  runs: 'Enter a whole number of runs',
};

// A blank entry is null: the default applies. Anything else must be a positive number the server
// can store: it is refused here, never turned into no limit or rounded to another value.
export function parseLimit(measure: BudgetMeasure, text: string): LimitParse {
  const trimmed = text.trim();
  if (!trimmed) return { ok: true, limit: null };
  if (!PLAIN_NUMBER.test(trimmed)) return { ok: false, error: 'Enter a number greater than zero, or leave it empty' };
  const scaled = Number(trimmed) * FACTOR[measure];
  if (!(scaled > 0)) return { ok: false, error: 'The limit must be greater than zero, or empty' };
  const value = Math.round(scaled);
  if (Math.abs(scaled - value) > 1e-6) return { ok: false, error: PRECISION_ERROR[measure] };
  if (!Number.isSafeInteger(value)) return { ok: false, error: 'That limit is too large' };
  return { ok: true, limit: value };
}

// The limit of an entry that was checked with parseLimit; null for blank and for invalid text.
export function inputToLimit(measure: BudgetMeasure, text: string): number | null {
  const parsed = parseLimit(measure, text);
  return parsed.ok ? parsed.limit : null;
}

// The error text of every invalid entry, by measure.
export function budgetInputErrors(inputs: BudgetInputs): Partial<Record<BudgetMeasure, string>> {
  const errors: Partial<Record<BudgetMeasure, string>> = {};
  BUDGET_MEASURES.forEach((measure) => {
    const parsed = parseLimit(measure, inputs[measure]);
    if (!parsed.ok) errors[measure] = parsed.error;
  });
  return errors;
}

// The inputs of a stored row (a default row, or a task's own); no row is all blank.
export function rowToInputs(row: Partial<BudgetFields> | null | undefined): BudgetInputs {
  return {
    time: limitToInput('time', row?.timeBudget),
    cost: limitToInput('cost', row?.costBudget),
    tokens: limitToInput('tokens', row?.tokensBudget),
    runs: limitToInput('runs', row?.runsBudget),
  };
}

// The row's own fields to write: a blank input is null, so the default applies.
export function inputsToRow(inputs: BudgetInputs): BudgetFields {
  return {
    timeBudget: inputToLimit('time', inputs.time),
    costBudget: inputToLimit('cost', inputs.cost),
    tokensBudget: inputToLimit('tokens', inputs.tokens),
    runsBudget: inputToLimit('runs', inputs.runs),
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
