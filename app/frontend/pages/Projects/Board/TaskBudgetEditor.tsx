import { ActionIcon, Badge, Box, Button, Group, Select, Stack, Text, TextInput, Tooltip } from '@mantine/core';
import { IconCheck, IconPencil, IconX } from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import type TaskBudgetEntry from 'types/generated/TaskBudgetEntry';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { BUDGET_INPUT_LABELS, BUDGET_MEASURES, limitToInput, parseLimit, type BudgetMeasure } from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { apiV1ProjectTaskBudgetPath } from 'shared/routes';

import { jsonHeaders, type Column } from './types';

const SOURCE_LABELS: Record<TaskBudgetEntry['source'], string> = {
  inherited: 'Inherited',
  overridden: 'Overridden',
  own: 'Own',
  unlimited: 'No limit for this task',
};

type Change = {
  workflowId: number | null;
  measure: BudgetMeasure;
  mode: 'limit' | 'unlimited' | 'inherit';
  limitValue?: number;
};

// The task's budget entries: the project's inherited limits, overrides, "no limit for this task",
// and limits of the task's own (docs/design/task-budgets.md §5).
type EditorProps = {
  projectId: number;
  taskId: number;
  columns: Column[];
  canExecute: boolean;
  refreshKey?: string;
};

// Keyed on the task, so the entries, the open edit and the typed values of one task never
// carry over to the next one, nor does a load that is still on its way.
export function TaskBudgetEditor(props: EditorProps) {
  return <TaskBudgetEditorBody key={props.taskId} {...props} />;
}

function TaskBudgetEditorBody({ projectId, taskId, columns, canExecute, refreshKey }: EditorProps) {
  const enabled = useFeatureFlag('taskBudgets');
  const [entries, setEntries] = useState<TaskBudgetEntry[] | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState('');
  const [newScope, setNewScope] = useState<string>('whole');
  const [newMeasure, setNewMeasure] = useState<BudgetMeasure>('time');
  const [newValue, setNewValue] = useState('');
  const [draftTouched, setDraftTouched] = useState(false);
  const [newTouched, setNewTouched] = useState(false);

  const workflows = useMemo(() => {
    const seen = new Map<number, string>();
    columns.forEach((c) => {
      if (c.workflowBinding)
        seen.set(
          c.workflowBinding.workflowId,
          c.workflowBinding.workflowName ?? `Workflow ${c.workflowBinding.workflowId}`,
        );
    });
    return [...seen].map(([id, name]) => ({ value: String(id), label: name }));
  }, [columns]);

  useEffect(() => {
    if (!enabled) return;
    let current = true;
    apiRequest<{ entries: TaskBudgetEntry[] }>(apiV1ProjectTaskBudgetPath(projectId, taskId))
      .then((body) => current && setEntries(body.entries))
      .catch((error) => notifyApiFailure(error, 'The budget could not be loaded'));
    return () => {
      current = false;
    };
  }, [enabled, projectId, taskId, refreshKey]);

  const send = useCallback(
    async (change: Change) => {
      try {
        const body = await apiRequest<{ entries: TaskBudgetEntry[] }>(apiV1ProjectTaskBudgetPath(projectId, taskId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify(change),
        });
        setEntries(body.entries);
        setEditing(null);
        return true;
      } catch (error) {
        notifyApiFailure(error, 'The budget was not saved');
        return false;
      }
    },
    [projectId, taskId],
  );

  if (!enabled || entries === null) return null;

  const keyOf = (e: TaskBudgetEntry) => `${e.workflowId ?? 'whole'}:${e.measure}`;

  // A blank entry is not a limit to save: "No limit" and "Inherit" are the ways to clear one.
  const limitError = (measure: BudgetMeasure, text: string) => {
    const parsed = parseLimit(measure, text);
    if (!parsed.ok) return parsed.error;
    return parsed.limit == null ? 'Enter a limit' : undefined;
  };

  const saveEdit = (e: TaskBudgetEntry) => {
    setDraftTouched(true);
    const parsed = parseLimit(e.measure, draft);
    if (!parsed.ok || parsed.limit == null) return;
    void send({ workflowId: e.workflowId, measure: e.measure, mode: 'limit', limitValue: parsed.limit });
  };

  const addEntry = async () => {
    setNewTouched(true);
    const parsed = parseLimit(newMeasure, newValue);
    if (!parsed.ok || parsed.limit == null) return;
    const value = parsed.limit;
    const ok = await send({
      workflowId: newScope === 'whole' ? null : Number(newScope),
      measure: newMeasure,
      mode: 'limit',
      limitValue: value,
    });
    if (ok) {
      setNewValue('');
      setNewTouched(false);
    }
  };

  return (
    <Box mb={20} data-testid="task-budget-editor">
      <Text size="xs" fw={600} tt="uppercase" c="dimmed" mb={8}>
        Budget
      </Text>
      <Stack gap={6}>
        {entries.length === 0 && (
          <Text size="xs" c="dimmed">
            No limits on this task.
          </Text>
        )}
        {entries.map((e) => (
          <Group key={keyOf(e)} gap="xs" justify="space-between" wrap="nowrap" align="center">
            <Box style={{ minWidth: 0 }}>
              <Text size="sm" c={e.usedUp ? 'red' : undefined}>
                {e.label}: {e.amounts ?? 'no limit for this task'}
              </Text>
              <Badge size="xs" variant="light" color={e.source === 'unlimited' ? 'gray' : 'blue'}>
                {SOURCE_LABELS[e.source]}
              </Badge>
            </Box>
            {!canExecute ? null : editing === keyOf(e) ? (
              <Group gap={4} wrap="nowrap">
                <TextInput
                  size="xs"
                  w={110}
                  inputMode="decimal"
                  aria-label={`New ${BUDGET_INPUT_LABELS[e.measure]} for ${e.label}`}
                  value={draft}
                  error={draftTouched ? limitError(e.measure, draft) : undefined}
                  onChange={(event) => setDraft(event.currentTarget.value)}
                  onBlur={() => setDraftTouched(true)}
                />
                <ActionIcon size="sm" aria-label="Save limit" onClick={() => saveEdit(e)}>
                  <IconCheck size={14} />
                </ActionIcon>
                <ActionIcon size="sm" variant="subtle" aria-label="Cancel" onClick={() => setEditing(null)}>
                  <IconX size={14} />
                </ActionIcon>
              </Group>
            ) : (
              <Group gap={4} wrap="nowrap">
                {e.source !== 'unlimited' && (
                  <Tooltip label="Change the limit for this task">
                    <ActionIcon
                      size="sm"
                      variant="subtle"
                      aria-label={`Edit ${e.label}`}
                      onClick={() => {
                        setEditing(keyOf(e));
                        setDraftTouched(false);
                        setDraft(limitToInput(e.measure, e.limit));
                      }}
                    >
                      <IconPencil size={14} />
                    </ActionIcon>
                  </Tooltip>
                )}
                {(e.source === 'inherited' || e.source === 'overridden') && (
                  <Button
                    size="compact-xs"
                    variant="subtle"
                    onClick={() => send({ workflowId: e.workflowId, measure: e.measure, mode: 'unlimited' })}
                  >
                    No limit
                  </Button>
                )}
                {(e.source === 'overridden' || e.source === 'unlimited') && (
                  <Button
                    size="compact-xs"
                    variant="subtle"
                    onClick={() => send({ workflowId: e.workflowId, measure: e.measure, mode: 'inherit' })}
                  >
                    Inherit
                  </Button>
                )}
                {e.source === 'own' && (
                  <Button
                    size="compact-xs"
                    variant="subtle"
                    color="red"
                    onClick={() => send({ workflowId: e.workflowId, measure: e.measure, mode: 'inherit' })}
                  >
                    Remove
                  </Button>
                )}
              </Group>
            )}
          </Group>
        ))}
        {canExecute && (
          <Group gap="xs" align="flex-end" wrap="wrap">
            <Select
              size="xs"
              w={130}
              label="Applies to"
              allowDeselect={false}
              data={[{ value: 'whole', label: 'Whole task' }, ...workflows]}
              value={newScope}
              onChange={(v) => setNewScope(v ?? 'whole')}
            />
            <Select
              size="xs"
              w={130}
              label="Measure"
              allowDeselect={false}
              data={BUDGET_MEASURES.map((m) => ({ value: m, label: BUDGET_INPUT_LABELS[m] }))}
              value={newMeasure}
              onChange={(v) => setNewMeasure((v as BudgetMeasure) ?? 'time')}
            />
            <TextInput
              size="xs"
              w={110}
              inputMode="decimal"
              label="Limit"
              value={newValue}
              error={newTouched ? limitError(newMeasure, newValue) : undefined}
              onChange={(event) => setNewValue(event.currentTarget.value)}
              onBlur={() => newValue.trim() !== '' && setNewTouched(true)}
            />
            <Button size="xs" variant="light" onClick={addEntry}>
              Add limit
            </Button>
          </Group>
        )}
      </Stack>
    </Box>
  );
}
