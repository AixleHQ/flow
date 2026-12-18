import { router } from '@inertiajs/react';
import {
  ActionIcon,
  Badge,
  Box,
  Button,
  Card,
  Group,
  Paper,
  Select,
  Stack,
  TagsInput,
  Text,
  TextInput,
} from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconArrowDown, IconArrowUp, IconForms, IconPlus, IconTrash } from '@tabler/icons-react';
import { useMemo, useRef, useState } from 'react';

import type BoardField from 'types/generated/BoardField';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { apiV1ProjectFieldPath, apiV1ProjectFieldsPath, reorderApiV1ProjectFieldsPath } from 'shared/routes';

import classes from './SettingsPage.module.css';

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

const jsonHeaders = { 'Content-Type': 'application/json' };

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

const typeLabel = (fieldType: FieldType) => TYPE_OPTIONS.find((option) => option.value === fieldType)?.label;

/** The fields every task of the project can hold besides its built-in ones. */
export function TaskFieldsCard({
  projectId,
  fields,
  canEdit,
}: {
  projectId: number;
  fields: BoardField[];
  canEdit: boolean;
}) {
  const saved = useMemo(() => fields.map(toState), [fields]);
  const savedKey = JSON.stringify(saved);
  const [syncedKey, setSyncedKey] = useState(savedKey);
  // What the server holds as far as this card knows: the props, or what a save just wrote before they reload.
  const [baseline, setBaseline] = useState(saved);
  const [rows, setRows] = useState(saved);
  const [deletedIds, setDeletedIds] = useState<number[]>([]);
  const [saving, setSaving] = useState(false);

  // Another card's save reloads every prop; only fields that really changed replace the rows being edited.
  if (savedKey !== syncedKey) {
    setSyncedKey(savedKey);
    setBaseline(saved);
    setRows(saved);
    setDeletedIds([]);
  }

  // A save that failed part-way has changed the fields already, so discarding must still reload them.
  const savedSome = useRef(false);

  const dirty = deletedIds.length > 0 || JSON.stringify(rows) !== JSON.stringify(baseline);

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

  const discard = () => {
    setRows(baseline);
    setDeletedIds([]);
    if (savedSome.current) router.reload({ only: ['board_fields'] });
    savedSome.current = false;
  };

  const save = async (): Promise<boolean> => {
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
              baseline.find((s) => s.id === row.id),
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
      return false;
    }
    const persisted = next.filter((row) => row.id);
    setBaseline(persisted);
    setRows(persisted);
    setDeletedIds([]);
    setSaving(false);
    savedSome.current = false;
    notifications.show({ message: 'Task fields saved', color: 'green' });
    router.reload({ only: ['board_fields'] });
    return true;
  };

  useUnsavedChanges({ dirty: canEdit && dirty, saving, onSave: save });

  return (
    <Card p={22} withBorder radius={8} component="section" aria-labelledby="task-fields-heading">
      <div className={classes.secLabel} id="task-fields-heading">
        <IconForms size={14} className={classes.secLabelIcon} />
        Task fields
      </div>
      <Text size="sm" c="dimmed" mb="md">
        Fields every task of this project can hold, besides its built-in ones. Workflows and the Flow MCP read and write
        them by key. Removing a field, or a choice, clears it from every task that held it.
      </Text>
      <Stack gap="sm">
        {rows.length === 0 && (
          <Text size="sm" c="dimmed">
            This project has no task fields yet.
          </Text>
        )}
        {rows.map((row, idx) =>
          canEdit ? (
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
                <ActionIcon
                  variant="subtle"
                  color="red"
                  size="md"
                  aria-label="Remove field"
                  onClick={() => remove(idx)}
                >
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
          ) : (
            <Paper key={row.id} p="sm" radius="sm" withBorder>
              <Group justify="space-between" gap="xs">
                <Text size="sm" fw={500}>
                  {row.label}
                </Text>
                <Text size="xs" c="dimmed">
                  {typeLabel(row.fieldType)}
                </Text>
              </Group>
              <Text size="xs" c="dimmed">
                Key: {row.key}
              </Text>
              {row.fieldType === 'enum' && row.options.length > 0 && (
                <Group gap={4} mt="xs">
                  {row.options.map((option) => (
                    <Badge key={option} variant="light" size="sm" tt="none">
                      {option}
                    </Badge>
                  ))}
                </Group>
              )}
              {row.description && (
                <Text size="sm" c="dimmed" mt="xs">
                  {row.description}
                </Text>
              )}
            </Paper>
          ),
        )}
      </Stack>
      {canEdit && (
        <Group mt="md" justify="space-between">
          <Button variant="outline" size="xs" leftSection={<IconPlus size={14} />} onClick={addField}>
            Add field
          </Button>
          {dirty && (
            <Group gap="sm">
              <Button variant="default" size="xs" onClick={discard} disabled={saving}>
                Cancel
              </Button>
              <Button size="xs" loading={saving} onClick={() => void save()}>
                Save
              </Button>
            </Group>
          )}
        </Group>
      )}
    </Card>
  );
}
