import { router } from '@inertiajs/react';
import {
  ActionIcon,
  Badge,
  Box,
  Button,
  Checkbox,
  Group,
  Select,
  Stack,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import { IconCheck, IconPencil, IconX } from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import type TaskBudget from 'types/generated/TaskBudget';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import {
  BUDGET_INPUT_LABELS,
  BUDGET_MEASURES,
  budgetField,
  limitToInput,
  parseLimit,
  type BudgetFields,
  type BudgetMeasure,
} from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { apiV1ProjectTaskBudgetPath } from 'shared/routes';

import { entryAmounts, entryLabel, type BudgetEntry } from './budgetEntries';
import { jsonHeaders } from './types';
import { useBudgetEntries } from './useBudgetEntries';

const SOURCE_LABELS: Record<BudgetEntry['source'], string> = {
  inherited: 'Inherited',
  overridden: 'Overridden',
  own: 'Own',
  unlimited: 'No limit for this task',
};

// A write: the task's own row for one workflow, or for the whole task, as stored.
type RowWrite = { workflowId: number | null } & Partial<BudgetFields & Record<`${BudgetMeasure}Unlimited`, boolean>>;

type EditorProps = {
  projectId: number;
  task: { id: number; taskBudgets?: TaskBudget[] };
  canExecute: boolean;
};

// Keyed on the task, so the open edit and the typed values of one task never carry over to the next.
export function TaskBudgetEditor(props: EditorProps) {
  return <TaskBudgetEditorBody key={props.task.id} {...props} />;
}

const keyOf = (entry: Pick<BudgetEntry, 'workflowId' | 'measure'>) => `${entry.workflowId ?? 'whole'}:${entry.measure}`;

function TaskBudgetEditorBody({ projectId, task, canExecute }: EditorProps) {
  const enabled = useFeatureFlag('taskBudgets');
  const { entries, defaults, workflowNames } = useBudgetEntries(task.taskBudgets);
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState('');
  const [draftUnlimited, setDraftUnlimited] = useState(false);
  const [draftTouched, setDraftTouched] = useState(false);
  const [newScope, setNewScope] = useState<string>('whole');
  const [newMeasure, setNewMeasure] = useState<BudgetMeasure>('time');
  const [newValue, setNewValue] = useState('');
  const [newTouched, setNewTouched] = useState(false);

  const workflows = useMemo(
    () => [...workflowNames].map(([id, name]) => ({ value: String(id), label: name })),
    [workflowNames],
  );
  const ownRows = new Map((task.taskBudgets ?? []).map((row) => [row.workflowId, row]));
  const defaultRows = new Map(defaults.map((row) => [row.workflowId, row]));

  if (!enabled) return null;

  const send = async (write: RowWrite) => {
    try {
      await apiRequest(apiV1ProjectTaskBudgetPath(projectId, task.id), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify(write),
      });
      router.reload({ only: ['selected_task', 'tasks'] });
      setEditing(null);
      return true;
    } catch (error) {
      notifyApiFailure(error, 'The budget was not saved');
      return false;
    }
  };

  const draftError = (measure: BudgetMeasure, text: string) => {
    const parsed = parseLimit(measure, text);
    return parsed.ok ? undefined : parsed.error;
  };

  const startEdit = (entry: BudgetEntry) => {
    const row = ownRows.get(entry.workflowId);
    setEditing(keyOf(entry));
    setDraftTouched(false);
    setDraft(limitToInput(entry.measure, row?.[budgetField(entry.measure)]));
    setDraftUnlimited(!!row?.[`${entry.measure}Unlimited`]);
  };

  const saveEdit = (entry: BudgetEntry) => {
    setDraftTouched(true);
    const parsed = parseLimit(entry.measure, draft);
    if (!parsed.ok) return;
    void send({
      workflowId: entry.workflowId,
      [budgetField(entry.measure)]: draftUnlimited ? null : parsed.limit,
      [`${entry.measure}Unlimited`]: draftUnlimited,
    });
  };

  const addEntry = async () => {
    setNewTouched(true);
    const parsed = parseLimit(newMeasure, newValue);
    if (!parsed.ok || parsed.limit == null) return;
    const ok = await send({
      workflowId: newScope === 'whole' ? null : Number(newScope),
      [budgetField(newMeasure)]: parsed.limit,
      [`${newMeasure}Unlimited`]: false,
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
        {entries.map((entry) => {
          const defaultLimit = defaultRows.get(entry.workflowId)?.[budgetField(entry.measure)];
          return (
            <Stack key={keyOf(entry)} gap={4}>
              <Group gap="xs" justify="space-between" wrap="nowrap" align="center">
                <Box style={{ minWidth: 0 }}>
                  <Text size="sm" c={entry.usedUp ? 'red' : undefined}>
                    {entryLabel(entry, workflowNames)}: {entryAmounts(entry) ?? 'no limit for this task'}
                  </Text>
                  <Badge size="xs" variant="light" color={entry.source === 'unlimited' ? 'gray' : 'blue'}>
                    {SOURCE_LABELS[entry.source]}
                  </Badge>
                </Box>
                {canExecute && editing !== keyOf(entry) && (
                  <Tooltip label="Change the limit for this task">
                    <ActionIcon
                      size="sm"
                      variant="subtle"
                      aria-label={`Edit ${entryLabel(entry, workflowNames)}`}
                      onClick={() => startEdit(entry)}
                    >
                      <IconPencil size={14} />
                    </ActionIcon>
                  </Tooltip>
                )}
              </Group>
              {canExecute && editing === keyOf(entry) && (
                <Group gap={4} wrap="nowrap" align="flex-start">
                  <TextInput
                    size="xs"
                    w={130}
                    inputMode="decimal"
                    aria-label={`New ${BUDGET_INPUT_LABELS[entry.measure]} for ${entryLabel(entry, workflowNames)}`}
                    placeholder={defaultLimit != null ? limitToInput(entry.measure, defaultLimit) : 'No default'}
                    disabled={draftUnlimited}
                    value={draft}
                    error={draftTouched ? draftError(entry.measure, draft) : undefined}
                    onChange={(event) => setDraft(event.currentTarget.value)}
                    onBlur={() => setDraftTouched(true)}
                  />
                  <Checkbox
                    size="xs"
                    mt={6}
                    label="No limit for this task"
                    checked={draftUnlimited}
                    onChange={(event) => setDraftUnlimited(event.currentTarget.checked)}
                  />
                  <ActionIcon size="sm" mt={3} aria-label="Save limit" onClick={() => saveEdit(entry)}>
                    <IconCheck size={14} />
                  </ActionIcon>
                  <ActionIcon size="sm" mt={3} variant="subtle" aria-label="Cancel" onClick={() => setEditing(null)}>
                    <IconX size={14} />
                  </ActionIcon>
                </Group>
              )}
            </Stack>
          );
        })}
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
              error={newTouched ? draftError(newMeasure, newValue) : undefined}
              onChange={(event) => setNewValue(event.currentTarget.value)}
              onBlur={() => newValue.trim() !== '' && setNewTouched(true)}
            />
            <Button size="xs" variant="light" disabled={newValue.trim() === ''} onClick={addEntry}>
              Add limit
            </Button>
          </Group>
        )}
      </Stack>
    </Box>
  );
}
