import type { ChatChannel } from 'shared/resources/chat-channels/types';

// A trigger as the triggers API serializes it (WorkflowTriggers::Serializer).
// snake_case: it arrives over the JSON API, not as Inertia props.
export interface Trigger {
  id: number;
  kind: string;
  // What starts the run: board, chat, schedule, webhook, email, tracker or event.
  source?: string;
  // The messenger a chat trigger listens to, e.g. slack.
  chat_provider?: string | null;
  // The one channel a chat trigger listens to; null until it has one, and it cannot be switched on before.
  chat_channel?: ChatChannel | null;
  event_type: string;
  name?: string | null;
  trigger_mode?: string;
  cooldown_seconds?: number;
  // What a run tells the conversation or issue it came from: none, failures or lifecycle.
  status_reporting?: string;
  // Button-click chat triggers (event_type chat.action): who may click — project_members or
  // anyone — and whether the first click replaces the buttons. Sent on every trigger, used by those only.
  clickable_by?: string;
  lock_buttons?: boolean;
  enabled?: boolean;
  column_name?: string;
  board_column_id?: number;
  subject_policy?: string;
  subject_column_id?: number | null;
  subject_title_template?: string | null;
  filter_predicate?: Record<string, unknown>;
  schedule_config?: { cron?: string; timezone?: string; skip_while_running?: boolean };
  // Tracker triggers: the tracker listened to (null = any), and what a change
  // Aixle itself made does.
  project_tracker_id?: number | null;
  // Pull-request triggers: the repository listened to (null = any repository of the project).
  repository_id?: number | null;
  aixle_changes?: string;
  // Copy the issue's files onto the run's task when a run starts.
  copy_attachments?: boolean;
  verification_strategy?: string | null;
  webhook_url?: string | null;
  email_inbox?: EmailInbox | null;
  workflow_id?: number | null;
  workflow_name?: string | null;
  // Who added the trigger, or whom an admin has since pointed it at. Off-board
  // kinds run as this user and use their credentials; null on rows created
  // before the creator was recorded (or whose account was deleted), and those
  // are skipped instead of firing unattended.
  created_by?: { id: number; name: string } | null;
  // Off-board kinds: the project team whose members run the trigger, one picked
  // per run. Set, it takes over from created_by as who the trigger runs as.
  run_as_team?: { id: number; name: string } | null;
}

export type EmailSenderPolicy = 'anyone' | 'members' | 'list';

// The address an email trigger listens on.
export interface EmailInbox {
  id: number;
  address: string;
  // The chosen start of the address; null when all of it is random.
  address_name: string | null;
  sender_policy: EmailSenderPolicy;
  // Addresses (alice@example.com) and domains (@example.com) a list policy lets in.
  allowed_senders: string[];
  sender_name: string | null;
  // Set when too many replies bounced or were reported as spam; replies stay off until resumed.
  replies_paused: boolean;
}

export type TriggerEmailOutcome = 'started' | 'joined' | 'filtered' | 'not_started';

// How one recipient of a reply fared, from the mail service's events; for a
// bounce report, each recipient it says failed.
export interface TriggerEmailRecipient {
  address: string;
  status: 'delivered' | 'suppressed' | 'bounced' | 'complained';
  // The receiving server's reason, e.g. "550 5.1.10 RecipientNotFound".
  detail: string | null;
}

// One message that reached an email trigger's address, or a reply sent from it.
export interface TriggerEmail {
  id: number;
  direction: 'in' | 'out';
  from: string;
  to: string[];
  cc: string[];
  subject: string | null;
  status: string;
  drop_reason: string | null;
  // What an accepted email led to; null for one dropped or sent.
  outcome: TriggerEmailOutcome | null;
  recipients: TriggerEmailRecipient[];
  created_at: string;
  workflow_run_id: number | null;
  board_task_number: number | null;
}

export interface RunAsMember {
  id: number;
  name: string;
  // A member without an agent can't carry a run, so the picker shows them disabled.
  agent_connected: boolean;
}

export interface RunAsTeam {
  id: number;
  name: string;
}

// Whether the viewer may change who an off-board trigger runs as; members and
// teams are sent only to those who may.
export interface RunAsOptions {
  editable: boolean;
  members: RunAsMember[];
  teams?: RunAsTeam[];
}

export interface TriggerColumnOption {
  id: number;
  name: string;
  boundWorkflowName?: string | null;
}

export interface TriggerWorkflowOption {
  id: number;
  name: string;
}

// The trigger form's pickers arrive as Inertia props, so these are camelCase.
// A channel connected to the company; `id` is the registry id a trigger is saved with.
export interface ChatConversationOption {
  id: number;
  name: string | null;
  label: string;
  kind: string;
  teamName: string | null;
  workspace: string | null;
  provider: string;
}

// A repository on a code host that a pull-request trigger can listen to.
export interface TriggerRepository {
  id: number;
  fullName: string;
  displayName: string;
  provider: 'github' | 'gitlab' | 'bitbucket' | 'azure_devops';
  // Whether Aixle knows the account it is mentioned by through this repository's connection.
  mentionsRecognized: boolean;
}

export interface ChatProviderOption {
  key: string;
  label: string;
  // The bot's name in the messenger; null until a Slack install has reported it.
  botName: string | null;
  conversations: ChatConversationOption[];
}
