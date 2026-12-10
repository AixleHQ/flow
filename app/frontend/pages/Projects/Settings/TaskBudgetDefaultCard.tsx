import { router } from '@inertiajs/react';
import { Box, Button, Card, Text, Title } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { useState } from 'react';

import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { budgetInputErrors, inputsToRow, rowToInputs, type BudgetInputs, type BudgetMeasure } from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyProjectSettingsPath } from 'shared/routes';
import { BudgetLimitFields } from 'shared/ui/BudgetLimitFields';
import { HelpTip } from 'shared/ui/HelpTip';

const HELP =
  'Caps what one task may spend across all its runs. Once a limit is used up, no new run of the task starts. Every task of the project inherits it and counts its whole history, so a limit added now can stop old tasks at their next run. Tokens count only runtimes that report tokens. A blank field means no limit.';

const sameInputs = (a: BudgetInputs, b: BudgetInputs) =>
  (Object.keys(a) as BudgetMeasure[]).every((measure) => a[measure] === b[measure]);

// The project's default task budget, on a card of its own with its own Save. It writes only the
// default; the general settings above it are saved by their own button.
export function TaskBudgetDefaultCard({
  projectId,
  defaults,
  error,
}: {
  projectId: number;
  defaults: TaskBudgetDefault[];
  error?: string;
}) {
  const enabled = useFeatureFlag('taskBudgets');
  const saved = rowToInputs(defaults.find((row) => row.workflowId == null));
  const [values, setValues] = useState<BudgetInputs>(saved);
  const [saveTried, setSaveTried] = useState(false);
  const [saving, setSaving] = useState(false);
  const dirty = !sameInputs(values, saved);
  const valid = Object.keys(budgetInputErrors(values)).length === 0;

  const save = () =>
    new Promise<boolean>((resolve) => {
      setSaveTried(true);
      if (!valid) {
        resolve(false);
        return;
      }
      setSaving(true);
      router.patch(
        companyProjectSettingsPath(projectId),
        { taskBudgetDefault: inputsToRow(values) },
        {
          preserveScroll: true,
          onSuccess: () => {
            notifications.show({ message: 'Default task budget saved', color: 'green' });
            resolve(true);
          },
          onError: () => {
            notifications.show({ message: 'Failed to save the default task budget', color: 'red' });
            resolve(false);
          },
          onFinish: () => setSaving(false),
        },
      );
    });

  useUnsavedChanges({ dirty: enabled && dirty, saving, onSave: valid ? save : undefined });

  if (!enabled) return null;

  return (
    <Card p={20} withBorder radius={10} component="section" aria-labelledby="task-budget-default-heading">
      <Title order={2} fz={16} fw={600} id="task-budget-default-heading" display="flex" style={{ gap: 4 }}>
        Default task budget
        <HelpTip label={HELP} ariaLabel="About the default task budget" />
      </Title>
      <Box mt={14}>
        <BudgetLimitFields
          values={values}
          submitted={saveTried}
          onChange={(measure, value) => setValues((prev) => ({ ...prev, [measure]: value }))}
        />
        {error && (
          <Text size="xs" c="red" mt={4}>
            {error}
          </Text>
        )}
      </Box>
      <Box mt={14}>
        <Button size="xs" disabled={!dirty} loading={saving} onClick={() => void save()}>
          Save
        </Button>
      </Box>
    </Card>
  );
}
