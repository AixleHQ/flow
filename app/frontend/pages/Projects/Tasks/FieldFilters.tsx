import { Button, Popover, Stack, Text } from '@mantine/core';
import { IconAdjustments } from '@tabler/icons-react';

import type BoardField from 'types/generated/BoardField';

import { TaskFieldInput, type TaskFieldValue } from '../Board/TaskFieldInput';

/** The value a condition shows in its input: an equal value, or the text a text field contains. */
function inputValue(condition: unknown): TaskFieldValue {
  if (typeof condition === 'string' || typeof condition === 'number') return condition;
  if (condition && typeof condition === 'object' && 'contains' in condition) {
    const { contains } = condition as { contains: unknown };
    return typeof contains === 'string' ? contains : null;
  }
  return null;
}

/** One filter per task field: a text field matches what it contains, every other field its value. */
export function FieldFilters({
  fields,
  conditions,
  onChange,
}: {
  fields: BoardField[];
  conditions: Record<string, unknown>;
  onChange: (conditions: Record<string, unknown>) => void;
}) {
  const count = Object.keys(conditions).length;

  const set = (field: BoardField, value: TaskFieldValue) => {
    const rest = { ...conditions };
    delete rest[field.key];
    if (value === null || value === '') onChange(rest);
    else onChange({ ...rest, [field.key]: field.fieldType === 'text' ? { contains: String(value) } : value });
  };

  return (
    <Popover width={280} position="bottom-start" shadow="md" withinPortal>
      <Popover.Target>
        <Button
          variant="default"
          size="xs"
          leftSection={<IconAdjustments size={12} />}
          styles={{
            root: {
              fontWeight: 400,
              color: count > 0 ? 'var(--mantine-color-text)' : 'var(--mantine-color-dimmed)',
            },
          }}
        >
          Fields: {count > 0 ? count : 'All'}
        </Button>
      </Popover.Target>
      <Popover.Dropdown>
        <Stack gap="xs">
          {fields.map((field) => (
            <Stack gap={2} key={field.key}>
              <Text size="xs" c="dimmed" title={field.description ?? undefined}>
                {field.label}
              </Text>
              <TaskFieldInput
                field={field}
                value={inputValue(conditions[field.key])}
                onChange={(value) => set(field, value)}
                placeholder="Any"
              />
            </Stack>
          ))}
          {count > 0 && (
            <Button variant="subtle" color="gray" size="compact-xs" onClick={() => onChange({})}>
              Clear fields
            </Button>
          )}
        </Stack>
      </Popover.Dropdown>
    </Popover>
  );
}
