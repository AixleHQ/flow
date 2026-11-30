import { Select, Switch, TextInput } from '@mantine/core';
import type { ReactNode } from 'react';

import {
  ACTION_ID_MATCH_OPTIONS,
  ACTION_VALUE_MATCH_OPTIONS,
  type ChatActionValue,
  CLICKABLE_BY_OPTIONS,
} from './chatActionTrigger';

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
    <div style={{ fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)', marginBottom: 5 }}>{children}</div>
  );
}

function Hint({ children }: { children: ReactNode }) {
  return <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4 }}>{children}</div>;
}

interface Props {
  value: ChatActionValue;
  actionIdError: string | null;
  onChange: (value: ChatActionValue) => void;
}

export function ChatActionTriggerFields({ value, actionIdError, onChange }: Props) {
  const set = (changes: Partial<ChatActionValue>) => onChange({ ...value, ...changes });

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <FieldLabel>
          Action ID{' '}
          <span aria-hidden="true" style={{ color: 'var(--mantine-color-error)' }}>
            *
          </span>
        </FieldLabel>
        <div style={{ display: 'grid', gridTemplateColumns: '150px 1fr', gap: 12, alignItems: 'start' }}>
          <Select
            aria-label="Action ID match"
            data={ACTION_ID_MATCH_OPTIONS}
            value={value.actionIdOp}
            onChange={(v) => set({ actionIdOp: v ?? 'eq' })}
            allowDeselect={false}
            styles={inputStyles}
          />
          <TextInput
            aria-label="Action ID"
            placeholder="review_approve"
            required
            value={value.actionId}
            onChange={(e) => set({ actionId: e.currentTarget.value })}
            error={actionIdError}
            styles={inputStyles}
          />
        </div>
        <Hint>The action_id of the button, as the agent posts it — e.g. review_approve</Hint>
      </div>

      <div style={{ marginBottom: 12 }}>
        <FieldLabel>Button value</FieldLabel>
        <div style={{ display: 'grid', gridTemplateColumns: '150px 1fr', gap: 12 }}>
          <Select
            aria-label="Button value match"
            data={ACTION_VALUE_MATCH_OPTIONS}
            value={value.actionValueOp}
            onChange={(v) => set({ actionValueOp: v ?? 'contains' })}
            allowDeselect={false}
            styles={inputStyles}
          />
          <TextInput
            aria-label="Button value"
            placeholder="optional"
            value={value.actionValue}
            onChange={(e) => set({ actionValue: e.currentTarget.value })}
            styles={inputStyles}
          />
        </div>
        <Hint>Left empty, a click on the button starts a run whatever its value.</Hint>
      </div>

      <div style={{ marginBottom: 12 }}>
        <Select
          label="Who can click"
          data={CLICKABLE_BY_OPTIONS}
          value={value.clickableBy}
          onChange={(v) => set({ clickableBy: v ?? 'project_members' })}
          allowDeselect={false}
        />
      </div>

      <div style={{ marginBottom: 12 }}>
        <Switch
          label="Close the buttons after the first click"
          checked={value.lockButtons}
          onChange={(e) => set({ lockButtons: e.currentTarget.checked })}
        />
        <Hint>Replaces the button row with who chose what, so the decision is taken once.</Hint>
      </div>
    </>
  );
}
