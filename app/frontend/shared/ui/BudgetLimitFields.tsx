import { Checkbox, SimpleGrid, Stack, TextInput } from '@mantine/core';
import { useState } from 'react';

import {
  BUDGET_INPUT_LABELS,
  BUDGET_MEASURES,
  budgetInputErrors,
  type BudgetInputs,
  type BudgetMeasure,
} from 'shared/lib/budget';

export type BudgetUnlimited = Record<BudgetMeasure, boolean>;

// The four limit inputs of a task budget: time, cost, tokens and runs. Empty means no limit.
// An invalid entry shows its error once the field is left, or at once after a save was tried.
// With `unlimited` and `onUnlimitedChange`, each measure also has a "No limit for this task"
// checkbox, and `placeholders` shows what a blank field takes.
export function BudgetLimitFields({
  values,
  onChange,
  size = 'sm',
  submitted = false,
  placeholders,
  unlimited,
  onUnlimitedChange,
}: {
  values: BudgetInputs;
  onChange: (measure: BudgetMeasure, value: string) => void;
  size?: 'xs' | 'sm';
  submitted?: boolean;
  placeholders?: Partial<Record<BudgetMeasure, string>>;
  unlimited?: BudgetUnlimited;
  onUnlimitedChange?: (measure: BudgetMeasure, value: boolean) => void;
}) {
  const [blurred, setBlurred] = useState<Set<BudgetMeasure>>(new Set());
  const errors = budgetInputErrors(values);

  return (
    <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="xs">
      {BUDGET_MEASURES.map((measure) => {
        const off = !!unlimited?.[measure];
        return (
          <Stack key={measure} gap={4}>
            <TextInput
              size={size}
              label={BUDGET_INPUT_LABELS[measure]}
              placeholder={placeholders?.[measure] ?? 'No limit'}
              inputMode="decimal"
              value={values[measure]}
              disabled={off}
              onChange={(e) => onChange(measure, e.currentTarget.value)}
              onBlur={() => setBlurred((prev) => new Set(prev).add(measure))}
              error={!off && (submitted || blurred.has(measure)) ? errors[measure] : undefined}
            />
            {onUnlimitedChange && (
              <Checkbox
                size="xs"
                label="No limit for this task"
                aria-label={`No limit for this task: ${BUDGET_INPUT_LABELS[measure]}`}
                checked={off}
                onChange={(e) => onUnlimitedChange(measure, e.currentTarget.checked)}
              />
            )}
          </Stack>
        );
      })}
    </SimpleGrid>
  );
}
