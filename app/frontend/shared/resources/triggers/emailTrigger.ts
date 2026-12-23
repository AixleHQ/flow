import { conditionPredicate, type TriggerCondition } from './triggerCondition';
import type { EmailSenderPolicy, Trigger, TriggerEmail, TriggerEmailOutcome } from './types';

export interface EmailTriggerValue {
  name: string;
  addressName: string;
  senderPolicy: EmailSenderPolicy;
  allowedSenders: string[];
  senderName: string;
  subjectPolicy: string;
  subjectColumnId: string | null;
  subjectTitleTemplate: string;
  reportFailures: boolean;
}

export const SENDER_POLICY_OPTIONS: { value: EmailSenderPolicy; label: string }[] = [
  { value: 'anyone', label: 'Anyone' },
  { value: 'members', label: 'Project members' },
  { value: 'list', label: 'Only these addresses and domains' },
];

export const EMAIL_CARD_OPTIONS = [
  { value: 'find_or_create_task', label: 'One card per email thread' },
  { value: 'none', label: 'No card' },
];

export const EMAIL_FILTER_FIELDS = [
  'email.subject',
  'email.from.address',
  'email.from.domain',
  'email.from.name',
  'email.tag',
  'email.is_reply',
  'email.has_attachments',
  'email.authenticated',
];

const BOOLEAN_FIELDS = ['email.is_reply', 'email.has_attachments', 'email.authenticated'];

// TriggerFilter compares with ==, so the string "true" the form holds would never match the event's boolean.
export function emailFilterPredicate(condition: TriggerCondition): Record<string, unknown> {
  const field = condition.field.trim();
  const flag = condition.value.trim();
  if (!BOOLEAN_FIELDS.includes(field) || (flag !== 'true' && flag !== 'false')) return conditionPredicate(condition);
  const value = flag === 'true';
  return { [field]: condition.op === 'eq' ? value : { op: condition.op, value } };
}

const ADDRESS_PATTERN = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const DOMAIN_PATTERN = /^@[^@\s]+\.[^@\s]+$/;

export const isSenderEntry = (entry: string) => ADDRESS_PATTERN.test(entry) || DOMAIN_PATTERN.test(entry);

export function allowedSendersError(value: EmailTriggerValue, submitted: boolean): string | null {
  if (value.senderPolicy !== 'list') return null;
  const invalid = value.allowedSenders.filter((entry) => !isSenderEntry(entry));
  if (invalid.length > 0) return `Not an address or a domain: ${invalid.join(', ')}`;
  if (submitted && value.allowedSenders.length === 0) return 'Add at least one address or domain';
  return null;
}

export function emailValueFromTrigger(trigger: Trigger | null, defaultColumnId: string | null): EmailTriggerValue {
  const inbox = trigger?.email_inbox;
  return {
    name: trigger?.name ?? '',
    addressName: inbox?.address_name ?? '',
    senderPolicy: inbox?.sender_policy ?? 'anyone',
    allowedSenders: inbox?.allowed_senders ?? [],
    senderName: inbox?.sender_name ?? '',
    subjectPolicy: trigger?.subject_policy ?? (defaultColumnId ? 'find_or_create_task' : 'none'),
    subjectColumnId: trigger?.subject_column_id?.toString() ?? defaultColumnId,
    subjectTitleTemplate: trigger?.subject_title_template ?? '',
    reportFailures: trigger ? trigger.status_reporting !== 'none' : true,
  };
}

// The server takes a-z, 0-9 and single hyphens, 40 characters at most. A trailing
// hyphen stays while typing, or "deck-review" could not be typed.
export const typedAddressName = (value: string) =>
  value
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-/, '')
    .slice(0, 40);

export const addressNameOf = (typed: string) => typed.replace(/-$/, '');

// An edit sends no address name: Change address is what gives a new address.
export function emailTriggerPayload(value: EmailTriggerValue, isEdit: boolean): Record<string, unknown> {
  const name = value.name.trim();
  const senderName = value.senderName.trim();
  const email: Record<string, unknown> = {
    sender_policy: value.senderPolicy,
    allowed_senders: value.senderPolicy === 'list' ? value.allowedSenders : [],
  };
  const payload: Record<string, unknown> = {
    subject_policy: value.subjectPolicy,
    status_reporting: value.reportFailures ? 'failures' : 'none',
    email,
  };
  if (isEdit) {
    payload.name = name || null;
    email.sender_name = senderName || null;
  } else {
    if (name) payload.name = name;
    if (senderName) email.sender_name = senderName;
    const addressName = addressNameOf(value.addressName);
    if (addressName) email.address_name = addressName;
  }
  if (value.subjectPolicy !== 'none') {
    payload.subject_column_id = value.subjectColumnId;
    if (value.subjectTitleTemplate.trim()) payload.subject_title_template = value.subjectTitleTemplate.trim();
  }
  return payload;
}

export const DROP_REASON_LABELS: Record<string, string> = {
  unknown_address: 'Unknown address',
  disabled: 'Trigger off',
  duplicate: 'Duplicate',
  virus: 'Virus',
  spam: 'Spam',
  automatic: 'Automatic message',
  own_message: 'Sent by Flow',
  sender_not_allowed: 'Sender not allowed',
  rate_limited: 'Rate limited',
};

const STATUS_LABELS: Record<string, string> = {
  sent: 'Sent',
  delivered: 'Delivered',
  bounced: 'Bounced',
  complained: 'Marked as spam',
};

const OUTCOME_LABELS: Record<TriggerEmailOutcome, string> = {
  started: 'Run started',
  joined: 'Joined the run',
  filtered: 'Filtered out',
  not_started: 'Not started',
};

const FAILED_STATUSES = ['bounced', 'complained'];

// The recipients a reply did not reach, or a bounce report names.
export const failedRecipients = (email: TriggerEmail) =>
  email.recipients.filter((recipient) => recipient.status !== 'delivered');

const humanize = (value: string) => {
  const words = value.replace(/_/g, ' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
};

export function emailOutcome(email: TriggerEmail): { label: string; failed: boolean } {
  const failures = failedRecipients(email);
  if (email.drop_reason === 'automatic' && failures.length > 0) return { label: 'Bounce report', failed: true };
  if (email.drop_reason) {
    return { label: DROP_REASON_LABELS[email.drop_reason] ?? humanize(email.drop_reason), failed: true };
  }
  if (email.outcome) {
    return { label: OUTCOME_LABELS[email.outcome], failed: email.outcome === 'not_started' };
  }
  // An address on the suppression list is refused without changing the reply's
  // status, so the recipients decide too.
  const status = FAILED_STATUSES.includes(email.status) || failures.length === 0 ? email.status : 'bounced';
  return {
    label: STATUS_LABELS[status] ?? humanize(status),
    failed: FAILED_STATUSES.includes(status),
  };
}
