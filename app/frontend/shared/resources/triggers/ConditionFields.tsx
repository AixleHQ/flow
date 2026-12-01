import { Autocomplete, Select, TextInput } from '@mantine/core';
import type { ReactNode } from 'react';

import type { TriggerCondition } from './triggerCondition';

const OPERATORS = ['eq', 'ne', 'contains', 'starts_with', 'ends_with'].map((o) => ({ value: o, label: o }));

const inputStyles = {
  input: {
    background: 'var(--app-bg-paper)',
    border: '1px solid var(--app-border-default)',
    borderRadius: 5,
    fontSize: 13,
  },
};

function FieldLabel({ children }: { children: ReactNode }) {
  return (
    <label
      style={{
        fontSize: 13,
        fontWeight: 500,
        color: 'var(--app-text-primary)',
        display: 'block',
        marginBottom: 5,
      }}
    >
      {children}
    </label>
  );
}

interface Props {
  value: TriggerCondition;
  onChange: (value: TriggerCondition) => void;
  fieldPlaceholder: string;
  valuePlaceholder: string;
  fieldSuggestions?: string[];
}

export function ConditionFields({ value, onChange, fieldPlaceholder, valuePlaceholder, fieldSuggestions }: Props) {
  const set = (changes: Partial<TriggerCondition>) => onChange({ ...value, ...changes });

  return (
    <>
      <div style={{ fontSize: 12, fontWeight: 500, color: 'var(--app-text-secondary)', marginBottom: 8 }}>
        Only when (optional)
      </div>
      <div style={{ display: 'grid', gridTemplateColumns: '1fr 90px 1fr', gap: 10, marginBottom: 12 }}>
        <div>
          <FieldLabel>Field</FieldLabel>
          {fieldSuggestions ? (
            <Autocomplete
              aria-label="Field"
              placeholder={fieldPlaceholder}
              data={fieldSuggestions}
              value={value.field}
              onChange={(field) => set({ field })}
              styles={inputStyles}
            />
          ) : (
            <TextInput
              aria-label="Field"
              placeholder={fieldPlaceholder}
              value={value.field}
              onChange={(e) => set({ field: e.currentTarget.value })}
              styles={inputStyles}
            />
          )}
        </div>
        <div>
          <FieldLabel>Op</FieldLabel>
          <Select
            aria-label="Op"
            data={OPERATORS}
            value={value.op}
            onChange={(op) => set({ op: op ?? 'eq' })}
            allowDeselect={false}
            styles={inputStyles}
          />
        </div>
        <div>
          <FieldLabel>Value</FieldLabel>
          <TextInput
            aria-label="Value"
            placeholder={valuePlaceholder}
            value={value.value}
            onChange={(e) => set({ value: e.currentTarget.value })}
            styles={inputStyles}
          />
        </div>
      </div>
    </>
  );
}
