import { NumberInput, Select, Textarea } from '@mantine/core';
import { DatePickerInput } from '@mantine/dates';

import type BoardField from 'types/generated/BoardField';

export type TaskFieldValue = string | number | null;

// The board's property rows draw their inputs borderless, like the built-in Type and Priority.
const UNSTYLED_INPUT = { input: { fontSize: 13, padding: '6px 9px', marginLeft: -9 } };

/**
 * One board field's value, as its type asks for it. `onChange` reports every edit; `onBlur`
 * lets a caller that saves on its own (the task drawer) save a text or number once typing ends.
 * An emptied input reports null, which clears the value on the server.
 */
export function TaskFieldInput({
  field,
  value,
  onChange,
  onBlur,
  disabled = false,
  unstyled = false,
  placeholder = 'Empty',
}: {
  field: BoardField;
  value: TaskFieldValue;
  onChange: (value: TaskFieldValue) => void;
  onBlur?: () => void;
  disabled?: boolean;
  unstyled?: boolean;
  placeholder?: string;
}) {
  const common = {
    'aria-label': field.label,
    placeholder,
    disabled,
    size: 'xs' as const,
    variant: unstyled ? ('unstyled' as const) : undefined,
    styles: unstyled ? UNSTYLED_INPUT : undefined,
  };

  switch (field.fieldType) {
    case 'number':
      return (
        <NumberInput
          {...common}
          value={value ?? ''}
          onChange={(next) => onChange(next === '' ? null : next)}
          onBlur={onBlur}
          hideControls
        />
      );
    case 'date':
      return (
        <DatePickerInput
          {...common}
          value={typeof value === 'string' ? value : null}
          onChange={(next) => onChange(next || null)}
          valueFormat="MMM D, YYYY"
          clearable
        />
      );
    case 'enum':
      return (
        <Select
          {...common}
          data={field.options}
          value={typeof value === 'string' ? value : null}
          onChange={(next) => onChange(next)}
          clearable
        />
      );
    default:
      return (
        <Textarea
          {...common}
          value={value == null ? '' : String(value)}
          onChange={(event) => onChange(event.currentTarget.value === '' ? null : event.currentTarget.value)}
          onBlur={onBlur}
          autosize
          minRows={1}
          maxRows={6}
        />
      );
  }
}
