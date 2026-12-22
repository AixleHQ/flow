import type { EmailInbox, Trigger, TriggerEmail, TriggerRepository } from 'shared/resources/triggers/types';

import { buildChatChannel } from './chatChannel';

export const buildChatTrigger = (overrides: Partial<Trigger> = {}): Trigger => ({
  id: 2,
  kind: 'chat',
  source: 'chat',
  chat_provider: 'slack',
  chat_channel: buildChatChannel(),
  event_type: 'chat.message',
  filter_predicate: { provider: 'slack' },
  status_reporting: 'lifecycle',
  clickable_by: 'project_members',
  lock_buttons: true,
  subject_policy: 'none',
  enabled: true,
  ...overrides,
});

export const buildChatActionTrigger = (overrides: Partial<Trigger> = {}): Trigger =>
  buildChatTrigger({
    id: 4,
    event_type: 'chat.action',
    filter_predicate: { provider: 'slack', 'action.id': 'review_approve' },
    ...overrides,
  });

export const buildPullRequestTrigger = (overrides: Partial<Trigger> = {}): Trigger => ({
  id: 31,
  kind: 'pull_request',
  source: 'pull_request',
  event_type: 'pull_request.review.submitted',
  repository_id: null,
  aixle_changes: 'ignore',
  filter_predicate: {},
  subject_policy: 'none',
  subject_column_id: null,
  subject_title_template: null,
  enabled: true,
  ...overrides,
});

export const buildTriggerRepository = (overrides: Partial<TriggerRepository> = {}): TriggerRepository => ({
  id: 8,
  fullName: 'acme/storefront',
  displayName: overrides.fullName ?? 'acme/storefront',
  provider: 'github',
  mentionsRecognized: true,
  ...overrides,
});

export const buildEmailInbox = (overrides: Partial<EmailInbox> = {}): EmailInbox => ({
  id: 12,
  address: 'k7f3q9m2xa4tb8wd@in.flow.example.com',
  address_name: null,
  sender_policy: 'anyone',
  allowed_senders: [],
  sender_name: null,
  replies_paused: false,
  ...overrides,
});

export const buildEmailTrigger = (overrides: Partial<Trigger> = {}): Trigger => ({
  id: 51,
  kind: 'email',
  source: 'email',
  event_type: 'email.received',
  name: 'Deck review',
  filter_predicate: {},
  subject_policy: 'find_or_create_task',
  subject_column_id: 1,
  subject_title_template: null,
  status_reporting: 'failures',
  enabled: true,
  email_inbox: buildEmailInbox(),
  ...overrides,
});

export const buildTriggerEmail = (overrides: Partial<TriggerEmail> = {}): TriggerEmail => ({
  id: 301,
  direction: 'in',
  from: 'alice@example.com',
  to: ['k7f3q9m2xa4tb8wd@in.flow.example.com'],
  cc: [],
  subject: 'Review the Q3 deck',
  status: 'accepted',
  drop_reason: null,
  outcome: null,
  recipients: [],
  created_at: '2026-12-01T10:00:00Z',
  workflow_run_id: null,
  board_task_number: null,
  ...overrides,
});
