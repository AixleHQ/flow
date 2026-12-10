import { Box, Button, Group, Progress, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import type TaskBudget from 'types/generated/TaskBudget';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { HelpTip } from 'shared/ui/HelpTip';

import { entryAmounts, entryLabel } from './budgetEntries';
import { TaskBudgetEditor } from './TaskBudgetEditor';
import { useBudgetEntries } from './useBudgetEntries';

type SectionProps = {
  projectId: number;
  task: { id: number; taskBudgets?: TaskBudget[] };
  canExecute: boolean;
};

const HELP =
  'Caps what this task may spend across its runs. Once a limit is used up, no new run it covers starts; a run that has started runs to the end. Nothing restarts by itself after a limit is raised: start the run again. Tokens count only runtimes that report tokens.';

// The top of the task's Runs tab: one row per limit in effect, and one button that opens the panel
// to change them. Keyed on the task, so an open panel never carries over to the next task.
export function TaskBudgetSection(props: SectionProps) {
  return <TaskBudgetSectionBody key={props.task.id} {...props} />;
}

function TaskBudgetSectionBody({ projectId, task, canExecute }: SectionProps) {
  const enabled = useFeatureFlag('taskBudgets');
  const { entries, defaults, workflowNames } = useBudgetEntries(task.taskBudgets);
  const [editing, setEditing] = useState(false);

  if (!enabled) return null;

  return (
    <Box data-testid="task-budget-section">
      <Group justify="space-between" align="center">
        <Group gap={4}>
          <Text size="xs" fw={600} tt="uppercase" c="dimmed">
            Budget
          </Text>
          <HelpTip label={HELP} ariaLabel="About the task budget" />
        </Group>
        {canExecute && (
          <Button size="compact-xs" variant="light" aria-expanded={editing} onClick={() => setEditing((open) => !open)}>
            {entries.length > 0 ? 'Edit limits' : 'Set limits'}
          </Button>
        )}
      </Group>
      {entries.length > 0 && (
        <Stack gap={8} mt={8}>
          {entries.map((entry) => {
            const label = entryLabel(entry, workflowNames);
            const amounts = entryAmounts(entry, ' / ');
            return (
              <Box key={`${entry.workflowId ?? 'total'}:${entry.measure}`}>
                <Group justify="space-between" gap="xs" wrap="nowrap">
                  <Text size="xs" c={entry.usedUp ? 'red' : undefined}>
                    {label}
                  </Text>
                  <Text size="xs" c={entry.usedUp ? 'red' : 'dimmed'}>
                    {amounts}
                  </Text>
                </Group>
                <Progress
                  size={4}
                  mt={2}
                  value={entry.ratio * 100}
                  color={entry.usedUp ? 'red' : 'blue'}
                  aria-label={`${label}: ${amounts}`}
                />
              </Box>
            );
          })}
        </Stack>
      )}
      {canExecute && editing && (
        <TaskBudgetEditor
          projectId={projectId}
          taskId={task.id}
          taskBudgets={task.taskBudgets}
          defaults={defaults}
          workflowNames={workflowNames}
          onClose={() => setEditing(false)}
        />
      )}
    </Box>
  );
}
