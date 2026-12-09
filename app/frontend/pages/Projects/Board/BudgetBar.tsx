import { Box, Progress, Stack, Text, Tooltip } from '@mantine/core';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';

import { entryAmounts, entryLabel, limitedEntries, nearestEntry, type BudgetEntry } from './budgetEntries';
import type { Task } from './types';
import { useBudgetEntries } from './useBudgetEntries';

function BudgetPopup({ entries, label }: { entries: BudgetEntry[]; label: (entry: BudgetEntry) => string }) {
  return (
    <Stack gap={2}>
      {entries.map((entry) => (
        <Text key={`${entry.workflowId ?? 'total'}:${entry.measure}`} size="xs" c={entry.usedUp ? 'red.3' : undefined}>
          {label(entry)}: {entryAmounts(entry)}
          {entry.usedUp ? ' (used up)' : ''}
        </Text>
      ))}
    </Stack>
  );
}

// The card's budget: a bar for the entry nearest its limit; the popup lists every entry
// with absolute values. Hidden unless the company has task budgets on.
export function BudgetBar({ task }: { task: Pick<Task, 'taskBudgets'> }) {
  const enabled = useFeatureFlag('taskBudgets');
  const { entries, workflowNames } = useBudgetEntries(task.taskBudgets);
  const limited = limitedEntries(entries);
  const nearest = nearestEntry(limited);
  if (!enabled || !nearest) return null;

  const label = (entry: BudgetEntry) => entryLabel(entry, workflowNames);
  const usedUp = limited.find((entry) => entry.usedUp);
  const color = usedUp ? 'red' : nearest.ratio >= 0.8 ? 'orange' : 'blue';

  return (
    <Tooltip label={<BudgetPopup entries={limited} label={label} />} multiline maw={320} withArrow>
      <Box mt={6} data-testid="budget-bar">
        <Progress
          value={nearest.ratio * 100}
          color={color}
          size="xs"
          aria-label={`${label(nearest)}: ${entryAmounts(nearest)}`}
        />
        {usedUp && (
          <Text size="xs" c="red" mt={2} lineClamp={1}>
            Budget used up: {label(usedUp)}
          </Text>
        )}
      </Box>
    </Tooltip>
  );
}
