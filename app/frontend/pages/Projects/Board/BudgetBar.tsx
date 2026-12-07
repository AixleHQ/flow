import { Box, Progress, Stack, Text, Tooltip } from '@mantine/core';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';

import type { Task } from './types';

type Budget = NonNullable<Task['budget']>;

function BudgetPopup({ budget }: { budget: Budget }) {
  return (
    <Stack gap={2}>
      {budget.entries.map((entry) => (
        <Text key={`${entry.label}`} size="xs" c={entry.usedUp ? 'red.3' : undefined}>
          {entry.label}: {entry.amounts}
          {entry.usedUp ? ' (used up)' : ''}
        </Text>
      ))}
    </Stack>
  );
}

// The card's budget: a bar for the entry nearest its limit; the popup lists every entry
// with absolute values. Hidden unless the company has task budgets on.
export function BudgetBar({ budget }: { budget: Task['budget'] }) {
  const enabled = useFeatureFlag('taskBudgets');
  if (!enabled || !budget) return null;

  const { nearest, usedUp } = budget;
  const color = usedUp ? 'red' : nearest.ratio >= 0.8 ? 'orange' : 'blue';

  return (
    <Tooltip label={<BudgetPopup budget={budget} />} multiline maw={320} withArrow>
      <Box mt={6} data-testid="budget-bar">
        <Progress
          value={nearest.ratio * 100}
          color={color}
          size="xs"
          aria-label={`${nearest.label}: ${nearest.amounts}`}
        />
        {usedUp && (
          <Text size="xs" c="red" mt={2} lineClamp={1}>
            Budget used up: {usedUp.label}
          </Text>
        )}
      </Box>
    </Tooltip>
  );
}
