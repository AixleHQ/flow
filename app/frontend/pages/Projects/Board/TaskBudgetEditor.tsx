import { router } from '@inertiajs/react';
import { Box, Button, Group, Select, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import {
  BUDGET_MEASURES,
  budgetField,
  budgetInputErrors,
  inputToLimit,
  limitToInput,
  rowToInputs,
  type BudgetInputs,
  type BudgetMeasure,
} from 'shared/lib/budget';
import { apiV1ProjectTaskBudgetPath } from 'shared/routes';
import { BudgetLimitFields, type BudgetUnlimited } from 'shared/ui/BudgetLimitFields';

import { budgetScopes, scopeLabel } from './budgetEntries';
import { jsonHeaders } from './types';

// What the person has typed for one scope: the whole task (null) or one workflow.
type ScopeDraft = { inputs: BudgetInputs; unlimited: BudgetUnlimited };

const unlimitedOf = (row: TaskBudget | undefined): BudgetUnlimited => ({
  time: !!row?.timeUnlimited,
  cost: !!row?.costUnlimited,
  tokens: !!row?.tokensUnlimited,
  runs: !!row?.runsUnlimited,
});

const draftOf = (row: TaskBudget | undefined): ScopeDraft => ({
  inputs: rowToInputs(row),
  unlimited: unlimitedOf(row),
});

const keyOf = (workflowId: number | null) => String(workflowId ?? 'whole');

// The task's own row of one scope, as the PATCH takes it: a measure with no limit for this task
// has no value, a blank one takes the default.
function writeOf(workflowId: number | null, draft: ScopeDraft) {
  const row: Record<string, number | boolean | null> = { workflowId };
  BUDGET_MEASURES.forEach((measure) => {
    const off = draft.unlimited[measure];
    row[budgetField(measure)] = off ? null : inputToLimit(measure, draft.inputs[measure]);
    row[`${measure}Unlimited`] = off;
  });
  return row;
}

const hasErrors = (draft: ScopeDraft) =>
  BUDGET_MEASURES.some((measure) => !draft.unlimited[measure] && budgetInputErrors(draft.inputs)[measure]);

type EditorProps = {
  projectId: number;
  taskId: number;
  taskBudgets: TaskBudget[] | undefined;
  defaults: TaskBudgetDefault[];
  workflowNames: Map<number, string>;
  onClose: () => void;
};

// The panel the budget section's button opens: per scope and measure, a number field (blank takes
// the default, shown as the placeholder) and "No limit for this task", and a way to add a limit
// for another workflow. One Save writes every scope that changed.
export function TaskBudgetEditor({ projectId, taskId, taskBudgets, defaults, workflowNames, onClose }: EditorProps) {
  const [drafts, setDrafts] = useState<Record<string, ScopeDraft>>({});
  const [added, setAdded] = useState<number[]>([]);
  const [submitted, setSubmitted] = useState(false);
  const [saving, setSaving] = useState(false);

  const ownRows = new Map((taskBudgets ?? []).map((row) => [row.workflowId, row]));
  const defaultRows = new Map(defaults.map((row) => [row.workflowId, row]));
  const scopes = [
    ...budgetScopes(taskBudgets, defaults),
    ...added.filter((id) => !ownRows.has(id) && !defaultRows.has(id)),
  ];

  const initial = (workflowId: number | null) => draftOf(ownRows.get(workflowId));
  const draft = (workflowId: number | null) => drafts[keyOf(workflowId)] ?? initial(workflowId);
  const setDraft = (workflowId: number | null, next: ScopeDraft) =>
    setDrafts((prev) => ({ ...prev, [keyOf(workflowId)]: next }));
  const changed = (workflowId: number | null) =>
    JSON.stringify(draft(workflowId)) !== JSON.stringify(initial(workflowId));

  const addable = [...workflowNames]
    .filter(([id]) => !scopes.includes(id))
    .map(([id, name]) => ({ value: String(id), label: name }));

  const save = async () => {
    setSubmitted(true);
    const dirty = scopes.filter(changed);
    if (dirty.some((workflowId) => hasErrors(draft(workflowId)))) return;
    setSaving(true);
    try {
      for (const workflowId of dirty) {
        await apiRequest(apiV1ProjectTaskBudgetPath(projectId, taskId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({ taskBudget: writeOf(workflowId, draft(workflowId)) }),
        });
      }
      router.reload({ only: ['selected_task', 'tasks'] });
      onClose();
    } catch (error) {
      notifyApiFailure(error, 'The budget was not saved');
    } finally {
      setSaving(false);
    }
  };

  return (
    <Stack gap="sm" mt="xs" data-testid="task-budget-editor">
      {scopes.map((workflowId) => {
        const current = draft(workflowId);
        const defaultRow = defaultRows.get(workflowId);
        const placeholders = Object.fromEntries(
          BUDGET_MEASURES.map((measure: BudgetMeasure) => {
            const value = defaultRow?.[budgetField(measure)];
            return [measure, value != null ? limitToInput(measure, value) : 'No default'];
          }),
        );
        return (
          <Box key={keyOf(workflowId)}>
            <Text size="xs" fw={600} mb={4}>
              {workflowId == null ? 'Whole task' : scopeLabel(workflowId, workflowNames)}
            </Text>
            <BudgetLimitFields
              size="xs"
              values={current.inputs}
              submitted={submitted}
              placeholders={placeholders}
              unlimited={current.unlimited}
              onChange={(measure, value) =>
                setDraft(workflowId, { ...current, inputs: { ...current.inputs, [measure]: value } })
              }
              onUnlimitedChange={(measure, value) =>
                setDraft(workflowId, { ...current, unlimited: { ...current.unlimited, [measure]: value } })
              }
            />
          </Box>
        );
      })}
      {addable.length > 0 && (
        <Select
          size="xs"
          label="Add a limit for another workflow"
          placeholder="Choose a workflow"
          data={addable}
          value={null}
          onChange={(value) => value && setAdded((prev) => [...prev, Number(value)])}
        />
      )}
      <Group gap="xs">
        <Button size="xs" loading={saving} onClick={save}>
          Save limits
        </Button>
        <Button size="xs" variant="subtle" onClick={onClose}>
          Cancel
        </Button>
      </Group>
    </Stack>
  );
}
