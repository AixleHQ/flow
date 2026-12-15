import { router } from '@inertiajs/react';
import { ActionIcon, Box, Button, Group, Modal, Paper, Select, Stack, TagsInput, Text, TextInput } from '@mantine/core';
import { IconArrowDown, IconArrowUp, IconPlus, IconTrash } from '@tabler/icons-react';
import { useEffect, useMemo, useRef, useState } from 'react';

import type BoardField from 'types/generated/BoardField';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { apiV1ProjectFieldPath, apiV1ProjectFieldsPath, reorderApiV1ProjectFieldsPath } from 'shared/routes';

import { jsonHeaders } from './types';

type FieldType = BoardField['fieldType'];

interface FieldState {
  id: number | null;
  key: string;
  label: string;
  fieldType: FieldType;
  options: string[];
  description: string;
}

const TYPE_OPTIONS: Array<{ value: FieldType; label: string }> = [
  { value: 'text', label: 'Text' },
  { value: 'number', label: 'Number' },
  { value: 'date', label: 'Date' },
  { value: 'enum', label: 'Choice' },
];

const toState = (field: BoardField): FieldState => ({
  id: field.id,
  key: field.key,
  label: field.label,
  fieldType: field.fieldType,
  options: field.options,
  description: field.description ?? '',
});

const payload = (row: FieldState) => ({
  boardField: {
    label: row.label.trim(),
    fieldType: row.fieldType,
    options: row.fieldType === 'enum' ? row.options : [],
    description: row.description.trim() || null,
  },
});

const changed = (row: FieldState, saved: FieldState | undefined) =>
  !saved || JSON.stringify(payload(row)) !== JSON.stringify(payload(saved));

/** The fields every task of the board can hold besides its built-in ones. */
export function TaskFieldsDialog({
  opened,
  onClose,
  projectId,
  fields,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  fields: BoardField[];
}) {
  const saved = useMemo(() => fields.map(toState), [fields]);
  const [rows, setRows] = useState<FieldState[]>([]);
  const [deletedIds, setDeletedIds] = useState<number[]>([]);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (opened) {
      setRows(saved);
      setDeletedIds([]);
    }
  }, [opened, saved]);

  // A save that failed part-way has changed the board already, so closing must still refresh it.
  const savedSome = useRef(false);
  const close = () => {
    onClose();
    if (savedSome.current) router.reload({ only: ['board_fields', 'selected_task'] });
    savedSome.current = false;
  };

  const requestClose = useUnsavedChanges({
    opened,
    dirty: deletedIds.length > 0 || JSON.stringify(rows) !== JSON.stringify(saved),
    saving,
    onClose: close,
  });

  const update = (idx: number, patch: Partial<FieldState>) =>
    setRows((prev) => prev.map((row, i) => (i === idx ? { ...row, ...patch } : row)));

  const move = (idx: number, by: -1 | 1) =>
    setRows((prev) => {
      const next = [...prev];
      const target = idx + by;
      if (target < 0 || target >= next.length) return prev;
      [next[idx], next[target]] = [next[target], next[idx]];
      return next;
    });

  const remove = (idx: number) => {
    const row = rows[idx];
    if (row.id) setDeletedIds((prev) => [...prev, row.id!]);
    setRows((prev) => prev.filter((_, i) => i !== idx));
  };

  const addField = () =>
    setRows((prev) => [...prev, { id: null, key: '', label: '', fieldType: 'text', options: [], description: '' }]);

  const handleSave = async () => {
    setSaving(true);
    const next = [...rows];
    let pendingDeletes = [...deletedIds];
    try {
      for (const id of deletedIds) {
        await apiRequest(apiV1ProjectFieldPath(projectId, id), { method: 'DELETE' });
        savedSome.current = true;
        pendingDeletes = pendingDeletes.filter((pending) => pending !== id);
      }
      for (const [idx, row] of next.entries()) {
        if (row.id) {
          if (
            changed(
              row,
              saved.find((s) => s.id === row.id),
            )
          ) {
            await apiRequest(apiV1ProjectFieldPath(projectId, row.id), {
              method: 'PATCH',
              headers: jsonHeaders,
              body: JSON.stringify(payload(row)),
            });
            savedSome.current = true;
          }
        } else if (row.label.trim()) {
          const created = await apiRequest<BoardField>(apiV1ProjectFieldsPath(projectId), {
            method: 'POST',
            headers: jsonHeaders,
            body: JSON.stringify(payload(row)),
          });
          savedSome.current = true;
          next[idx] = { ...row, id: created.id, key: created.key };
        }
      }
      const ids = next.flatMap((row) => (row.id ? [row.id] : []));
      if (ids.length > 0) {
        await apiRequest(reorderApiV1ProjectFieldsPath(projectId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({ fieldIds: ids }),
        });
      }
    } catch (error) {
      notifyApiFailure(error, 'The fields were not saved');
      setRows(next);
      setDeletedIds(pendingDeletes);
      setSaving(false);
      return;
    }
    setSaving(false);
    savedSome.current = true;
    close();
  };

  return (
    <Modal opened={opened} onClose={requestClose} title="Task fields" centered size="lg">
      <Text size="sm" c="dimmed" mb="md">
        Fields every task of this board can hold, besides its built-in ones. Workflows and the Flow MCP read and write
        them by key. Removing a field, or a choice, clears it from every task that held it.
      </Text>
      <Stack gap="sm">
        {rows.length === 0 && (
          <Text size="sm" c="dimmed">
            This board has no task fields yet.
          </Text>
        )}
        {rows.map((row, idx) => (
          <Paper key={row.id ?? `new-${idx}`} p="sm" radius="sm" withBorder>
            <Group gap="xs" align="flex-start" wrap="nowrap">
              <TextInput
                aria-label="Field label"
                placeholder="Label, e.g. Start date"
                value={row.label}
                onChange={(event) => update(idx, { label: event.currentTarget.value })}
                description={row.id ? `Key: ${row.key}` : undefined}
                inputWrapperOrder={['label', 'input', 'description', 'error']}
                size="sm"
                style={{ flex: 1 }}
              />
              <Select
                aria-label="Field type"
                data={TYPE_OPTIONS}
                value={row.fieldType}
                onChange={(value) => value && update(idx, { fieldType: value as FieldType })}
                allowDeselect={false}
                size="sm"
                w={120}
              />
              <ActionIcon
                variant="subtle"
                size="md"
                aria-label="Move up"
                disabled={idx === 0}
                onClick={() => move(idx, -1)}
              >
                <IconArrowUp size={14} />
              </ActionIcon>
              <ActionIcon
                variant="subtle"
                size="md"
                aria-label="Move down"
                disabled={idx === rows.length - 1}
                onClick={() => move(idx, 1)}
              >
                <IconArrowDown size={14} />
              </ActionIcon>
              <ActionIcon variant="subtle" color="red" size="md" aria-label="Remove field" onClick={() => remove(idx)}>
                <IconTrash size={14} />
              </ActionIcon>
            </Group>
            <Box mt="xs">
              {row.fieldType === 'enum' && (
                <TagsInput
                  aria-label="Choices"
                  placeholder="Type a choice and press Enter"
                  value={row.options}
                  onChange={(options) => update(idx, { options })}
                  size="sm"
                  mb="xs"
                />
              )}
              <TextInput
                aria-label="Field description"
                placeholder="What the field is for (optional)"
                value={row.description}
                onChange={(event) => update(idx, { description: event.currentTarget.value })}
                size="sm"
              />
            </Box>
          </Paper>
        ))}
      </Stack>
      <Group mt="md" justify="space-between">
        <Button variant="outline" size="sm" leftSection={<IconPlus size={14} />} onClick={addField}>
          Add field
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
