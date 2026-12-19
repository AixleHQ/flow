import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { Link } from '@inertiajs/react';
import {
  ActionIcon,
  Badge,
  Box,
  Button,
  Collapse,
  Group,
  Paper,
  SegmentedControl,
  Select,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import {
  IconArrowBackUp,
  IconArrowsSplit2,
  IconBolt,
  IconGripVertical,
  IconInfoCircle,
  IconPlus,
  IconX,
} from '@tabler/icons-react';
import { useState } from 'react';

import type BoardWorkflow from 'types/generated/BoardWorkflow';

import { budgetInputErrors, summarizeInputs, type BudgetMeasure } from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { BudgetLimitFields } from 'shared/ui/BudgetLimitFields';
import { HelpTip } from 'shared/ui/HelpTip';

import { tasksStay } from './boardText';
import type { BoardLabel, ColState, Column } from './types';

type Binding = NonNullable<Column['workflowBinding']>;

const REMOVE_TIP = 'Remove from this board. The column and its tasks stay.';

export function SortableColumnRow({
  col,
  savedName,
  nameError,
  otherBoards,
  tasksCount,
  binding,
  workflows,
  updateCol,
  onToggleRemove,
  onAddWorkflow,
  budgetShared = false,
  submitted = false,
  triggerHref,
}: {
  col: ColState;
  /** The column's name as saved: the row may have a rename typed into it. */
  savedName: string;
  nameError?: string;
  /** The other boards that hold the column. */
  otherBoards: BoardLabel[];
  tasksCount: number;
  binding: Binding | null;
  workflows: BoardWorkflow[];
  updateCol: <F extends 'name' | 'purpose' | 'budget'>(field: F, value: ColState[F]) => void;
  onToggleRemove: () => void;
  onAddWorkflow: (workflowId: number, triggerMode: 'auto' | 'manual') => Promise<boolean>;
  budgetShared?: boolean;
  submitted?: boolean;
  /** Where the chip of a column's trigger leads: the trigger, open in the Triggers page's form. */
  triggerHref?: (binding: Binding) => string;
}) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: col.uid });

  const budgetsEnabled = useFeatureFlag('taskBudgets');
  const [budgetOpen, setBudgetOpen] = useState(false);
  const [picking, setPicking] = useState(false);
  const [workflowId, setWorkflowId] = useState<string | null>(null);
  const [mode, setMode] = useState<'auto' | 'manual'>('auto');
  const [adding, setAdding] = useState(false);

  const style = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.5 : col.removed ? 0.6 : 1,
  };
  const removeLabel = col.removed
    ? 'Keep on this board'
    : col.id === null
      ? `Remove ${col.name || 'new column'}`
      : REMOVE_TIP;
  const orphaned = col.removed && otherBoards.length === 0 && tasksCount > 0;

  const addWorkflow = async () => {
    if (!workflowId) return;
    setAdding(true);
    const added = await onAddWorkflow(Number(workflowId), mode);
    setAdding(false);
    if (added) setPicking(false);
  };

  return (
    <Paper ref={setNodeRef} style={style} p="sm" radius="sm" withBorder>
      <Group gap="sm" wrap="nowrap" align="flex-start">
        <Box
          {...attributes}
          {...listeners}
          style={{ cursor: 'grab', touchAction: 'none', display: 'flex', marginTop: 11 }}
        >
          <IconGripVertical size={14} color="var(--mantine-color-dimmed)" />
        </Box>
        <TextInput
          placeholder="Column name"
          aria-label="Column name"
          value={col.name}
          disabled={col.removed}
          onChange={(e) => updateCol('name', e.currentTarget.value)}
          error={col.removed ? undefined : nameError}
          style={{ flex: 1 }}
          styles={{ input: { textDecoration: col.removed ? 'line-through' : undefined } }}
          size="sm"
        />
        <TextInput
          placeholder="Purpose (optional)"
          aria-label="Purpose"
          value={col.purpose}
          disabled={col.removed}
          onChange={(e) => updateCol('purpose', e.currentTarget.value)}
          style={{ flex: 1.3 }}
          size="sm"
        />
        <Tooltip label={removeLabel} withinPortal>
          <ActionIcon variant="subtle" color="gray" size="sm" mt={7} aria-label={removeLabel} onClick={onToggleRemove}>
            {col.removed ? <IconArrowBackUp size={14} /> : <IconX size={14} />}
          </ActionIcon>
        </Tooltip>
      </Group>

      {(col.id !== null || otherBoards.length > 0) && !col.removed && (
        <Group gap="sm" mt="xs" ml={22} wrap="wrap">
          {binding ? (
            <Badge
              variant="light"
              radius="sm"
              tt="none"
              fw={500}
              leftSection={<IconBolt size={11} />}
              {...(triggerHref ? { component: Link, href: triggerHref(binding), style: { cursor: 'pointer' } } : {})}
            >
              {`${binding.workflowName ?? 'Workflow'} · ${binding.triggerMode === 'manual' ? 'Manual' : 'Auto'}`}
            </Badge>
          ) : (
            col.id !== null &&
            !picking && (
              <Button
                variant="default"
                size="compact-xs"
                leftSection={<IconPlus size={11} />}
                styles={{ root: { borderStyle: 'dashed', fontWeight: 400 } }}
                onClick={() => setPicking(true)}
              >
                Add workflow
              </Button>
            )
          )}
          {otherBoards.length > 0 && (
            <Text size="xs" c="dimmed" style={{ display: 'inline-flex', alignItems: 'center', gap: 4 }}>
              <IconArrowsSplit2 size={12} aria-hidden />
              {`Also on ${otherBoards.map((b) => b.name).join(', ')}`}
            </Text>
          )}
          {budgetsEnabled && col.id !== null && binding && (
            <Group gap="xs">
              <Text size="xs" c="dimmed">
                Budget: {summarizeInputs(col.budget)}
              </Text>
              <Button variant="subtle" size="compact-xs" onClick={() => setBudgetOpen((open) => !open)}>
                {budgetOpen ? 'Hide' : 'Edit budget'}
              </Button>
            </Group>
          )}
        </Group>
      )}

      {picking && !binding && !col.removed && (
        <Group gap="xs" mt="xs" ml={22} wrap="wrap">
          <Select
            size="xs"
            w={200}
            aria-label="Workflow"
            placeholder="Pick a workflow"
            data={workflows.map((w) => ({ value: String(w.id), label: w.name }))}
            value={workflowId}
            onChange={setWorkflowId}
            searchable
          />
          <SegmentedControl
            size="xs"
            aria-label="Mode"
            value={mode}
            onChange={(value) => setMode(value as 'auto' | 'manual')}
            data={[
              { value: 'auto', label: 'Auto' },
              { value: 'manual', label: 'Manual' },
            ]}
          />
          <Button size="compact-sm" disabled={!workflowId} loading={adding} onClick={() => void addWorkflow()}>
            Add
          </Button>
          <Button size="compact-sm" variant="subtle" color="gray" onClick={() => setPicking(false)}>
            Cancel
          </Button>
        </Group>
      )}

      {budgetsEnabled && col.id !== null && binding && !col.removed && (
        <Collapse expanded={budgetOpen || (submitted && Object.keys(budgetInputErrors(col.budget)).length > 0)}>
          <Box ml={22} mt="xs">
            <Group gap={4} my={4}>
              <Text size="xs" c="dimmed">
                Limits
              </Text>
              <HelpTip
                label={`Caps the runs of this column’s workflow on a task. A blank field means no limit. Tokens count only runtimes that report tokens.${
                  budgetShared ? ' Another column uses the same workflow, so they share this budget and its spend.' : ''
                }`}
                ariaLabel="About the column budget"
              />
            </Group>
            <BudgetLimitFields
              size="xs"
              values={col.budget}
              submitted={submitted}
              onChange={(measure: BudgetMeasure, value: string) =>
                updateCol('budget', { ...col.budget, [measure]: value })
              }
            />
          </Box>
        </Collapse>
      )}

      {orphaned && (
        <Text
          size="xs"
          c="var(--app-warning-fg)"
          mt="xs"
          ml={22}
          style={{ display: 'flex', alignItems: 'center', gap: 6 }}
        >
          <IconInfoCircle size={13} aria-hidden />
          {`${savedName} will not be on any board. Its ${tasksStay(tasksCount)} in the project.`}
        </Text>
      )}
    </Paper>
  );
}
