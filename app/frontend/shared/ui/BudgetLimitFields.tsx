import { SimpleGrid, TextInput } from '@mantine/core';
import { useState } from 'react';

import {
  BUDGET_INPUT_LABELS,
  BUDGET_MEASURES,
  budgetInputErrors,
  type BudgetInputs,
  type BudgetMeasure,
} from 'shared/lib/budget';

// The four limit inputs of a task budget: time, cost, tokens and runs. Empty means no limit.
// An invalid entry shows its error once the field is left, or at once after a save was tried.
export function BudgetLimitFields({
  values,
  onChange,
  size = 'sm',
  submitted = false,
}: {
  values: BudgetInputs;
  onChange: (measure: BudgetMeasure, value: string) => void;
  size?: 'xs' | 'sm';
  submitted?: boolean;
}) {
  const [blurred, setBlurred] = useState<Set<BudgetMeasure>>(new Set());
  const errors = budgetInputErrors(values);

  return (
    <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="xs">
      {BUDGET_MEASURES.map((measure) => (
        <TextInput
          key={measure}
          size={size}
          label={BUDGET_INPUT_LABELS[measure]}
          placeholder="No limit"
          inputMode="decimal"
          value={values[measure]}
          onChange={(e) => onChange(measure, e.currentTarget.value)}
          onBlur={() => setBlurred((prev) => new Set(prev).add(measure))}
          error={submitted || blurred.has(measure) ? errors[measure] : undefined}
          description={measure === 'tokens' ? 'Counts only runtimes that report tokens' : undefined}
        />
      ))}
    </SimpleGrid>
  );
}
