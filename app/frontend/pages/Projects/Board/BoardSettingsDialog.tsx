import { DndContext, PointerSensor, closestCorners, useSensor, useSensors, type DragEndEvent } from '@dnd-kit/core';
import { SortableContext, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { router } from '@inertiajs/react';
import { Box, Button, Group, Modal, Stack, Text } from '@mantine/core';
import { IconPlus } from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { apiMutate, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { budgetInputErrors, inputsToRow, rowToInputs } from 'shared/lib/budget';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { apiV1ProjectColumnPath, apiV1ProjectColumnsPath, reorderApiV1ProjectColumnsPath } from 'shared/routes';

import { SortableColumnRow } from './SortableColumnRow';
import { jsonHeaders, type ColState, type Column } from './types';

// --- Board Settings Dialog (with drag-to-reorder columns) ---

const NO_DEFAULTS: TaskBudgetDefault[] = [];

const defaultOf = (c: Column, defaults: TaskBudgetDefault[]) =>
  defaults.find((row) => row.workflowId != null && row.workflowId === c.workflowBinding?.workflowId);

const toColState = (c: Column, defaults: TaskBudgetDefault[]): ColState => ({
  id: c.id,
  name: c.name,
  purpose: c.purpose ?? '',
  workflowId: c.workflowBinding?.workflowId ? String(c.workflowBinding.workflowId) : null,
  triggerMode: c.workflowBinding?.triggerMode ?? 'auto',
  bindingId: c.workflowBinding?.id ?? null,
  bindingChanged: false,
  budget: rowToInputs(defaultOf(c, defaults)),
});

// Another column is bound to the same workflow, so they share one budget and its spend.
const isBudgetShared = (cols: ColState[], idx: number) =>
  cols[idx].workflowId != null && cols.some((other, i) => i !== idx && other.workflowId === cols[idx].workflowId);

export function BoardSettingsDialog({
  opened,
  onClose,
  projectId,
  columns: initialColumns,
  budgetDefaults = NO_DEFAULTS,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  columns: Column[];
  budgetDefaults?: TaskBudgetDefault[];
}) {
  const [cols, setCols] = useState<ColState[]>([]);
  const [saving, setSaving] = useState(false);
  const [saveTried, setSaveTried] = useState(false);
  const [deletedIds, setDeletedIds] = useState<number[]>([]);

  const savedCols = useMemo(
    () => initialColumns.map((column) => toColState(column, budgetDefaults)),
    [initialColumns, budgetDefaults],
  );

  useEffect(() => {
    if (opened) {
      setCols(savedCols);
      setDeletedIds([]);
    }
  }, [opened, savedCols]);

  const requestClose = useUnsavedChanges({
    opened,
    dirty: JSON.stringify(cols) !== JSON.stringify(savedCols),
    saving,
    onClose,
  });

  const addColumn = () =>
    setCols((prev) => [
      ...prev,
      {
        id: null,
        name: '',
        purpose: '',
        workflowId: null,
        triggerMode: 'auto',
        bindingId: null,
        bindingChanged: false,
        budget: rowToInputs(null),
      },
    ]);

  const removeColumn = (idx: number) => {
    const col = cols[idx];
    if (col.id) setDeletedIds((prev) => [...prev, col.id!]);
    setCols((prev) => prev.filter((_, i) => i !== idx));
  };

  const updateCol = (idx: number, field: keyof ColState, value: ColState[keyof ColState]) => {
    setCols((prev) =>
      prev.map((c, i) => {
        if (i !== idx) return c;
        const updated = { ...c, [field]: value };
        if (['workflowId', 'triggerMode'].includes(field)) updated.bindingChanged = true;
        return updated;
      }),
    );
  };

  const settingsSensors = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 5 } }));

  const sortableIds = useMemo(() => cols.map((c, i) => (c.id ? `col-${c.id}` : `col-new-${i}`)), [cols]);

  const handleColumnDragEnd = useCallback((event: DragEndEvent) => {
    const { active, over } = event;
    if (!over || active.id === over.id) return;

    setCols((prev) => {
      const oldIndex = prev.findIndex((c, i) => (c.id ? `col-${c.id}` : `col-new-${i}`) === active.id);
      const newIndex = prev.findIndex((c, i) => (c.id ? `col-${c.id}` : `col-new-${i}`) === over.id);
      if (oldIndex === -1 || newIndex === -1) return prev;

      const next = [...prev];
      const [moved] = next.splice(oldIndex, 1);
      next.splice(newIndex, 0, moved);
      return next;
    });
  }, []);

  const handleSave = async () => {
    // An invalid limit stops the save: it would otherwise be sent as no limit or another value.
    if (cols.some((col) => Object.keys(budgetInputErrors(col.budget)).length > 0)) {
      setSaveTried(true);
      return;
    }
    setSaving(true);

    for (const id of deletedIds) {
      await apiMutate(apiV1ProjectColumnPath(projectId, id), { method: 'DELETE' });
    }

    const createdIdMap = new Map<number, number>();

    for (let i = 0; i < cols.length; i++) {
      const col = cols[i];
      if (col.id) {
        const orig = initialColumns.find((c) => c.id === col.id);
        const budgetChanged =
          !!orig && JSON.stringify(toColState(orig, budgetDefaults).budget) !== JSON.stringify(col.budget);
        if (orig && (orig.name !== col.name || (orig.purpose ?? '') !== col.purpose || budgetChanged)) {
          await apiMutate(apiV1ProjectColumnPath(projectId, col.id), {
            method: 'PATCH',
            headers: jsonHeaders,
            body: JSON.stringify({
              boardColumn: {
                name: col.name,
                purpose: col.purpose || null,
                ...(budgetChanged ? { budget: inputsToRow(col.budget) } : {}),
              },
            }),
          });
        }
      } else if (col.name.trim()) {
        try {
          const created = await apiRequest<{ id: number }>(apiV1ProjectColumnsPath(projectId), {
            method: 'POST',
            headers: jsonHeaders,
            body: JSON.stringify({ boardColumn: { name: col.name, purpose: col.purpose || null } }),
          });
          createdIdMap.set(i, created.id);
        } catch (error) {
          notifyApiFailure(error, `Column "${col.name}" was not created`);
        }
      }
    }

    const allIds = cols.map((c, i) => c.id ?? createdIdMap.get(i)).filter((id): id is number => id != null);
    if (allIds.length > 0) {
      await apiMutate(reorderApiV1ProjectColumnsPath(projectId), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ columnIds: allIds }),
      });
    }

    setSaving(false);
    onClose();
    router.reload({ only: ['columns', 'tasks', 'workflows', 'task_budget_defaults'] });
  };

  return (
    <Modal
      opened={opened}
      onClose={requestClose}
      title="Board Settings"
      centered
      size="xl"
      styles={{
        content: { display: 'flex', flexDirection: 'column', maxHeight: '80vh' },
        body: { flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column' },
      }}
    >
      <Text size="sm" c="dimmed" mb="md">
        Drag to reorder, rename, or remove columns. Assign workflows to auto-trigger when tasks enter a column.
      </Text>
      <DndContext sensors={settingsSensors} collisionDetection={closestCorners} onDragEnd={handleColumnDragEnd}>
        <SortableContext items={sortableIds} strategy={verticalListSortingStrategy}>
          <Box style={{ flex: 1, minHeight: 0, overflowY: 'auto', paddingRight: 4 }}>
            <Stack gap="md">
              {cols.map((col, idx) => (
                <SortableColumnRow
                  key={col.id ? `col-${col.id}` : `col-new-${idx}`}
                  col={col}
                  idx={idx}
                  updateCol={updateCol}
                  removeColumn={removeColumn}
                  budgetShared={isBudgetShared(cols, idx)}
                  submitted={saveTried}
                />
              ))}
            </Stack>
          </Box>
        </SortableContext>
      </DndContext>
      <Group mt="md" justify="space-between" style={{ flexShrink: 0 }}>
        <Button variant="outline" size="sm" leftSection={<IconPlus size={14} />} onClick={addColumn}>
          Add Column
        </Button>
        <Group gap="sm">
          <Button variant="outline" size="sm" onClick={requestClose}>
            Cancel
          </Button>
          <Button size="sm" loading={saving} onClick={handleSave}>
            Save
          </Button>
        </Group>
      </Group>
    </Modal>
  );
}
