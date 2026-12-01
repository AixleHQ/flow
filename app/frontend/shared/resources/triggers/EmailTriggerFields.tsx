import { Checkbox, Radio, Select, Stack, TagsInput, TextInput } from '@mantine/core';
import type { ReactNode } from 'react';

import {
  addressPrefixError,
  allowedSendersError,
  EMAIL_CARD_OPTIONS,
  SENDER_POLICY_OPTIONS,
  type EmailTriggerValue,
} from './emailTrigger';
import type { EmailSenderPolicy } from './types';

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
  value: EmailTriggerValue;
  onChange: (value: EmailTriggerValue) => void;
  columns: { value: string; label: string }[];
  isEdit: boolean;
  submitted: boolean;
  projectName?: string | null;
  // The saved address and what can be done with it, shown in place of the prefix once the trigger exists.
  address: ReactNode;
}

export function EmailTriggerFields({ value, onChange, columns, isEdit, submitted, projectName, address }: Props) {
  const set = (changes: Partial<EmailTriggerValue>) => onChange({ ...value, ...changes });
  const noBoard = columns.length === 0;
  const cardData = EMAIL_CARD_OPTIONS.map((o) => ({ ...o, disabled: noBoard && o.value !== 'none' }));
  const sendersError = allowedSendersError(value, submitted);

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <FieldLabel>Name</FieldLabel>
        <TextInput
          aria-label="Name"
          placeholder="Deck review"
          value={value.name}
          onChange={(e) => set({ name: e.currentTarget.value })}
          styles={inputStyles}
        />
      </div>

      {isEdit ? (
        address
      ) : (
        <div style={{ marginBottom: 12 }}>
          <FieldLabel>Address prefix</FieldLabel>
          <TextInput
            aria-label="Address prefix"
            placeholder="Taken from the name if left blank"
            value={value.addressPrefix}
            onChange={(e) => set({ addressPrefix: e.currentTarget.value })}
            error={addressPrefixError(value.addressPrefix)}
            styles={inputStyles}
          />
          <Hint>A random part is added, e.g. deck-review-k7f3q9m2xa@…</Hint>
        </div>
      )}

      <div style={{ marginBottom: 12 }}>
        <Radio.Group
          label="Who can send"
          value={value.senderPolicy}
          onChange={(v) => set({ senderPolicy: v as EmailSenderPolicy })}
        >
          <Stack gap={6} mt={6}>
            {SENDER_POLICY_OPTIONS.map((o) => (
              <Radio key={o.value} value={o.value} label={o.label} />
            ))}
          </Stack>
        </Radio.Group>
        {value.senderPolicy === 'list' && (
          <TagsInput
            aria-label="Allowed senders"
            placeholder={value.allowedSenders.length ? '' : 'alice@example.com or @example.com'}
            value={value.allowedSenders}
            onChange={(entries) => set({ allowedSenders: entries.map((e) => e.trim()).filter(Boolean) })}
            splitChars={[',', ' ', ';']}
            error={sendersError}
            mt={8}
            styles={inputStyles}
          />
        )}
        <Hint>
          {value.senderPolicy === 'anyone'
            ? 'Anyone who has the address can run this workflow and talk to its agent.'
            : 'Only senders whose mail passes DMARC count.'}
        </Hint>
      </div>

      <div style={{ marginBottom: 12 }}>
        <FieldLabel>Sender name for replies</FieldLabel>
        <TextInput
          aria-label="Sender name for replies"
          placeholder={projectName || 'Project name'}
          value={value.senderName}
          onChange={(e) => set({ senderName: e.currentTarget.value })}
          styles={inputStyles}
        />
      </div>

      <div style={{ marginBottom: 12 }}>
        <FieldLabel>Card</FieldLabel>
        <Select
          aria-label="Card"
          data={cardData}
          value={value.subjectPolicy}
          onChange={(v) => set({ subjectPolicy: v ?? 'none' })}
          allowDeselect={false}
          styles={inputStyles}
        />
        {noBoard && <Hint>This project has no board, so a run cannot get a card.</Hint>}
      </div>

      {value.subjectPolicy !== 'none' && (
        <>
          <div style={{ marginBottom: 12 }}>
            <FieldLabel>Task column</FieldLabel>
            <Select
              aria-label="Task column"
              data={columns}
              value={value.subjectColumnId}
              onChange={(v) => set({ subjectColumnId: v })}
              allowDeselect={false}
              styles={inputStyles}
            />
          </div>
          <div style={{ marginBottom: 12 }}>
            <FieldLabel>Task title template</FieldLabel>
            <TextInput
              aria-label="Task title template"
              placeholder="{{email.subject}}"
              value={value.subjectTitleTemplate}
              onChange={(e) => set({ subjectTitleTemplate: e.currentTarget.value })}
              styles={inputStyles}
            />
          </div>
        </>
      )}

      <div style={{ marginBottom: 12 }}>
        <Checkbox
          label="Report failures by email"
          checked={value.reportFailures}
          onChange={(e) => set({ reportFailures: e.currentTarget.checked })}
        />
        <Hint>When a run fails, the sender gets a short reply in the thread saying so.</Hint>
      </div>
    </>
  );
}
