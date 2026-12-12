import { router } from '@inertiajs/react';
import { Box, Button, Group, Select, SimpleGrid, Stack, Text, TextInput } from '@mantine/core';
import { useState } from 'react';

import type TaskBudget from 'types/generated/TaskBudget';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import {
  BUDGET_INPUT_LABELS,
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
import type { BudgetUnlimited } from 'shared/ui/BudgetLimitFields';

import { limitedMeasures, limitedScopes, scopeLabel } from './budgetEntries';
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

// The panel the budget section's button opens. It shows the whole task and each workflow with a
// limit in effect, and in each only the measures with a limit in effect: a number field (blank takes
// the default, shown as the placeholder) and a quiet "No limit for this task" button. Other measures
// are added from the section's "Add a limit" menu, other workflows from "Add a limit for another
// workflow". One Save writes every scope that changed.
export function TaskBudgetEditor({ projectId, taskId, taskBudgets, defaults, workflowNames, onClose }: EditorProps) {
  const [drafts, setDrafts] = useState<Record<string, ScopeDraft>>({});
  const [added, setAdded] = useState<number[]>([]);
  const [addedMeasures, setAddedMeasures] = useState<Record<string, BudgetMeasure[]>>({});
  const [submitted, setSubmitted] = useState(false);
  const [blurred, setBlurred] = useState<Set<string>>(new Set());
  const [saving, setSaving] = useState(false);

  const ownRows = new Map((taskBudgets ?? []).map((row) => [row.workflowId, row]));
  const defaultRows = new Map(defaults.map((row) => [row.workflowId, row]));
  const limited = limitedScopes(taskBudgets, defaults);
  const scopes = [...limited, ...added.filter((id) => !limited.includes(id))];
  const shownMeasures = (workflowId: number | null): BudgetMeasure[] => {
    const inEffect = limitedMeasures(ownRows.get(workflowId), defaultRows.get(workflowId));
    const extra = addedMeasures[keyOf(workflowId)] ?? [];
    return BUDGET_MEASURES.filter((measure) => inEffect.includes(measure) || extra.includes(measure));
  };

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
            return [measure, value != null ? limitToInput(measure, value) : 'No limit'];
          }),
        );
        const shown = shownMeasures(workflowId);
        const hidden = BUDGET_MEASURES.filter((measure) => !shown.includes(measure));
        return (
          <Box key={keyOf(workflowId)}>
            <Text size="xs" fw={600} mb={4}>
              {workflowId == null ? 'Whole task' : scopeLabel(workflowId, workflowNames)}
            </Text>
            <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="xs">
              {shown.map((measure) => {
                const off = current.unlimited[measure];
                const error = budgetInputErrors(current.inputs)[measure];
                return (
                  <Stack key={measure} gap={2}>
                    <TextInput
                      size="xs"
                      label={BUDGET_INPUT_LABELS[measure]}
                      placeholder={placeholders[measure]}
                      inputMode="decimal"
                      value={current.inputs[measure]}
                      disabled={off}
                      onChange={(e) =>
                        setDraft(workflowId, {
                          ...current,
                          inputs: { ...current.inputs, [measure]: e.currentTarget.value },
                        })
                      }
                      onBlur={() => setBlurred((prev) => new Set(prev).add(`${keyOf(workflowId)}:${measure}`))}
                      error={!off && (submitted || blurred.has(`${keyOf(workflowId)}:${measure}`)) ? error : undefined}
                    />
                    <Button
                      size="compact-xs"
                      variant="subtle"
                      color="gray"
                      style={{ alignSelf: 'flex-start' }}
                      aria-pressed={off}
                      aria-label={`No limit for this task: ${BUDGET_INPUT_LABELS[measure]}`}
                      onClick={() =>
                        setDraft(workflowId, {
                          ...current,
                          unlimited: { ...current.unlimited, [measure]: !off },
                        })
                      }
                    >
                      {off ? 'Use the limit again' : 'No limit for this task'}
                    </Button>
                  </Stack>
                );
              })}
            </SimpleGrid>
            {hidden.length > 0 && (
              <Select
                size="xs"
                mt={4}
                aria-label={`Add a limit to ${workflowId == null ? 'the whole task' : scopeLabel(workflowId, workflowNames)}`}
                placeholder="Add a limit…"
                data={hidden.map((measure) => ({ value: measure, label: BUDGET_INPUT_LABELS[measure] }))}
                value={null}
                onChange={(value) =>
                  value &&
                  setAddedMeasures((prev) => ({
                    ...prev,
                    [keyOf(workflowId)]: [...(prev[keyOf(workflowId)] ?? []), value as BudgetMeasure],
                  }))
                }
              />
            )}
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
