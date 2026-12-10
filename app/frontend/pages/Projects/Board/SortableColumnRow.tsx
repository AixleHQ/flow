import { useSortable } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { ActionIcon, Box, Button, Collapse, Group, Paper, Text, TextInput } from '@mantine/core';
import { IconGripVertical, IconTrash } from '@tabler/icons-react';
import { useState } from 'react';

import { budgetInputErrors, summarizeInputs, type BudgetMeasure } from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { BudgetLimitFields } from 'shared/ui/BudgetLimitFields';
import { HelpTip } from 'shared/ui/HelpTip';

import type { ColState } from './types';

export function SortableColumnRow({
  col,
  idx,
  updateCol,
  removeColumn,
  budgetShared = false,
  submitted = false,
}: {
  col: ColState;
  idx: number;
  updateCol: (idx: number, field: keyof ColState, value: ColState[keyof ColState]) => void;
  removeColumn: (idx: number) => void;
  budgetShared?: boolean;
  submitted?: boolean;
}) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({
    id: col.id ? `col-${col.id}` : `col-new-${idx}`,
  });

  const budgetsEnabled = useFeatureFlag('taskBudgets');
  const [budgetOpen, setBudgetOpen] = useState(false);

  const style = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.5 : 1,
  };

  return (
    <Paper ref={setNodeRef} style={style} p="sm" radius="sm" withBorder>
      <Group gap="sm" mb="xs">
        <Box {...attributes} {...listeners} style={{ cursor: 'grab', touchAction: 'none' }}>
          <IconGripVertical size={14} color="var(--mantine-color-dimmed)" />
        </Box>
        <TextInput
          placeholder="Column name"
          value={col.name}
          onChange={(e) => updateCol(idx, 'name', e.currentTarget.value)}
          style={{ flex: 1 }}
          size="sm"
        />
        <ActionIcon variant="subtle" color="red" size="sm" onClick={() => removeColumn(idx)}>
          <IconTrash size={14} />
        </ActionIcon>
      </Group>
      <TextInput
        placeholder="Purpose (optional)"
        value={col.purpose}
        onChange={(e) => updateCol(idx, 'purpose', e.currentTarget.value)}
        size="xs"
        mb="xs"
      />
      {budgetsEnabled && col.id != null && col.workflowId != null && (
        <Box mb="xs">
          <Group gap="xs">
            <Text size="xs" c="dimmed">
              Budget: {summarizeInputs(col.budget)}
            </Text>
            <Button variant="subtle" size="compact-xs" onClick={() => setBudgetOpen((open) => !open)}>
              {budgetOpen ? 'Hide' : 'Edit budget'}
            </Button>
          </Group>
          <Collapse expanded={budgetOpen || (submitted && Object.keys(budgetInputErrors(col.budget)).length > 0)}>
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
                updateCol(idx, 'budget', { ...col.budget, [measure]: value })
              }
            />
          </Collapse>
        </Box>
      )}
      <Text size="xs" c="dimmed">
        Triggers (incl. “task enters this column”) are configured per workflow — open a workflow and use the{' '}
        <b>Triggers</b> button.
      </Text>
    </Paper>
  );
}
