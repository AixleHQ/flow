import { Text } from '@mantine/core';
import dayjs from 'dayjs';
import { useEffect, useState } from 'react';

import type BoardField from 'types/generated/BoardField';

import { TaskFieldInput, type TaskFieldValue } from './TaskFieldInput';

function displayValue(field: BoardField, value: TaskFieldValue | undefined): string {
  if (value == null || value === '') return '—';
  if (field.fieldType === 'date' && typeof value === 'string') return dayjs(value).format('MMM D, YYYY');
  return String(value);
}

/** A field's name in a properties grid, its description on hover. */
export function TaskFieldLabel({ field }: { field: BoardField }) {
  return (
    <Text
      size="xs"
      c="dimmed"
      title={field.description ?? undefined}
      style={field.fieldType === 'text' ? { alignSelf: 'flex-start', paddingTop: 5 } : { lineHeight: '24px' }}
    >
      {field.label}
    </Text>
  );
}

function TaskFieldRow({
  field,
  value,
  canEdit,
  onSave,
}: {
  field: BoardField;
  value: TaskFieldValue;
  canEdit: boolean;
  onSave: (key: string, value: TaskFieldValue) => Promise<boolean>;
}) {
  const [draft, setDraft] = useState<TaskFieldValue>(value);
  useEffect(() => setDraft(value), [value]);

  const commit = async (next: TaskFieldValue) => {
    if (next === value) return;
    if (!(await onSave(field.key, next))) setDraft(value);
  };
  // A pick is the whole edit; typed text and numbers are saved when the input is left.
  const savesOnPick = field.fieldType === 'date' || field.fieldType === 'enum';

  return (
    <>
      <TaskFieldLabel field={field} />
      {canEdit ? (
        <TaskFieldInput
          field={field}
          value={draft}
          unstyled
          onChange={(next) => {
            setDraft(next);
            if (savesOnPick) void commit(next);
          }}
          onBlur={() => void commit(draft)}
        />
      ) : (
        <Text size="sm">{displayValue(field, value)}</Text>
      )}
    </>
  );
}

/** The board's own fields as rows of the task's properties grid, each saved on its own. */
export function TaskFieldRows({
  fields,
  values,
  canEdit,
  onSave,
}: {
  fields: BoardField[];
  values: Record<string, string | number>;
  canEdit: boolean;
  onSave: (key: string, value: TaskFieldValue) => Promise<boolean>;
}) {
  return (
    <>
      {fields.map((field) => (
        <TaskFieldRow
          key={field.id}
          field={field}
          value={values[field.key] ?? null}
          canEdit={canEdit}
          onSave={onSave}
        />
      ))}
    </>
  );
}
