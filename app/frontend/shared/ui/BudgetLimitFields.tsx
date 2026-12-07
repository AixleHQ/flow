import { NumberInput, SimpleGrid } from '@mantine/core';

import { BUDGET_INPUT_LABELS, BUDGET_MEASURES, type BudgetInputs, type BudgetMeasure } from 'shared/lib/budget';

// The four limit inputs of a task budget: time, cost, tokens and runs. Empty means no limit.
export function BudgetLimitFields({
  values,
  onChange,
  size = 'sm',
}: {
  values: BudgetInputs;
  onChange: (measure: BudgetMeasure, value: string) => void;
  size?: 'xs' | 'sm';
}) {
  return (
    <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="xs">
      {BUDGET_MEASURES.map((measure) => (
        <NumberInput
          key={measure}
          size={size}
          label={BUDGET_INPUT_LABELS[measure]}
          placeholder="No limit"
          min={0}
          allowNegative={false}
          decimalScale={measure === 'tokens' || measure === 'runs' ? 0 : 2}
          value={values[measure]}
          onChange={(v) => onChange(measure, v === '' || v == null ? '' : String(v))}
          description={measure === 'tokens' ? 'Counts only runtimes that report tokens' : undefined}
        />
      ))}
    </SimpleGrid>
  );
}
