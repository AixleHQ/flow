import { usePage } from '@inertiajs/react';
import {
  Button,
  Checkbox,
  type ComboboxData,
  type ComboboxItem,
  CopyButton,
  NumberInput,
  PasswordInput,
  Radio,
  SegmentedControl,
  Select,
  Stack,
  Switch,
  TextInput,
} from '@mantine/core';
import { IconCheck, IconCopy, IconLock, IconPlus, IconUser, IconUsers, IconX } from '@tabler/icons-react';
import cronstrue from 'cronstrue';
import { useCallback, useState } from 'react';

import { errorMessage } from 'shared/lib/apiError';
import { apiFetch } from 'shared/lib/apiFetch';
import { TIMEZONE_OPTIONS } from 'shared/lib/timezones';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { ConnectChannelModal } from 'shared/resources/chat-channels/ConnectChannelModal';
import type { ChatChannel } from 'shared/resources/chat-channels/types';
import { apiV1ProjectWorkflowTriggerPath, apiV1ProjectWorkflowTriggersPath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';

import {
  ACTION_ID_FIELD,
  ACTION_VALUE_FIELD,
  CHAT_ACTION_EVENT,
  CHAT_EVENT_OPTIONS,
  CHAT_MESSAGE_EVENT,
  chatActionConditions,
  chatActionValueFromTrigger,
  type ChatActionValue,
  type ChatEvent,
} from './chatActionTrigger';
import { ChatActionTriggerFields } from './ChatActionTriggerFields';
import { ConditionFields } from './ConditionFields';
import { CHAT_PROVIDER_LABELS } from './describeTrigger';
import { EmailAddressField, RecentEmails } from './EmailInbox';
import {
  allowedSendersError,
  EMAIL_FILTER_FIELDS,
  emailFilterPredicate,
  emailTriggerPayload,
  emailValueFromTrigger,
  type EmailTriggerValue,
} from './emailTrigger';
import { EmailTriggerFields } from './EmailTriggerFields';
import {
  pullRequestTriggerPayload,
  pullRequestValueFromTrigger,
  type PullRequestTriggerValue,
} from './pullRequestTrigger';
import { PullRequestTriggerFields } from './PullRequestTriggerFields';
import {
  trackerTriggerPayload,
  trackerValueFromTrigger,
  type TrackerOption,
  type TrackerTriggerValue,
} from './trackerTrigger';
import { TrackerTriggerFields } from './TrackerTriggerFields';
import { conditionFromPredicate, conditionPredicate, EMPTY_CONDITION } from './triggerCondition';
import classes from './TriggerFormPanel.module.css';
import { blockerText, type TriggerKind, triggerKindOptions } from './triggerKinds';
import type {
  ChatConversationOption,
  ChatProviderOption,
  EmailInbox,
  RunAsOptions,
  RunAsTeam,
  Trigger,
  TriggerColumnOption,
  TriggerRepository,
  TriggerWorkflowOption,
} from './types';

interface TriggerFormPanelProps {
  projectId: number;
  // The workflow the trigger belongs to. Without one (the project's Triggers
  // page), a new trigger's workflow is picked in the form.
  workflowId?: number;
  workflows?: TriggerWorkflowOption[];
  columns: TriggerColumnOption[];
  trackers?: TrackerOption[];
  // The project's repositories on a code host, which a pull-request trigger can listen to.
  repositories?: TriggerRepository[];
  // Messengers the company has connected, with the channels connected to the company in each.
  chatProviders?: ChatProviderOption[];
  emailTriggersAvailable?: boolean;
  // Suggested as the name replies are sent from.
  projectName?: string | null;
  editing: Trigger | null;
  runAs?: RunAsOptions | null;
  defaultKind: string;
  onClose: () => void;
  onSaved: () => void;
}

// Off-board triggers fire unattended: the run belongs to whoever added the
// trigger and uses their credentials. A column trigger's run belongs to the
// person the card puts on it, so its creator is provenance, not identity.
const OFF_BOARD_KINDS: TriggerKind[] = ['chat', 'webhook', 'email', 'schedule', 'tracker', 'pull_request'];

function describeCron(expr: string): { ok: boolean; text: string } {
  const value = expr.trim();
  if (!value) return { ok: false, text: 'Enter a cron expression' };
  try {
    return { ok: true, text: cronstrue.toString(value, { throwExceptionOnParseError: true, verbose: false }) };
  } catch {
    return { ok: false, text: 'Not a valid cron expression' };
  }
}

function chatFilterFromPredicate(pred: Record<string, unknown>): { op: string; value: string } {
  const text = pred.text;
  if (text && typeof text === 'object') {
    const t = text as { op?: string; value?: string };
    return { op: t.op ?? 'contains', value: t.value ?? '' };
  }
  if (typeof text === 'string') return { op: 'contains', value: text };
  return { op: 'contains', value: '' };
}

// The server refuses a condition on where a message came from — the trigger's channel says that
// (TriggerBinding::CHAT_ROUTING_KEYS) — so carrying one over would fail the save.
const CHAT_PLACE_KEYS = ['channel', 'conversation', 'workspace', 'team', 'integration_id', 'subject', 'service_url'];

const CHAT_FORM_KEYS = ['provider', 'text', ACTION_ID_FIELD, ACTION_VALUE_FIELD];

// Conditions set through the API or MCP that the form has no field for, such as the sender.
function chatConditionsKept(pred: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(pred).filter(
      ([key]) =>
        !CHAT_FORM_KEYS.includes(key) && !CHAT_PLACE_KEYS.some((root) => key === root || key.startsWith(`${root}.`)),
    ),
  );
}

const conversationOption = (channel: ChatChannel): ChatConversationOption => ({
  id: channel.id,
  name: channel.name,
  label: channel.label,
  kind: channel.kind,
  teamName: channel.team_name,
  workspace: channel.workspace,
  provider: channel.provider,
});

// Builds a ready-to-run curl command for the created webhook, adapting the auth
// headers to the chosen verification strategy.
function buildWebhookCurl(url: string, secret: string | undefined, verification: string): string {
  const s = secret || '<secret>';
  if (verification === 'hmac_sha256') {
    return [
      `BODY='{"hello":"world"}'`,
      `SIG=$(printf '%s' "$BODY" | openssl dgst -sha256 -hmac '${s}' | sed 's/^.* //')`,
      `curl -X POST '${url}' \\`,
      `  -H 'Content-Type: application/json' \\`,
      `  -H "X-Hub-Signature-256: sha256=$SIG" \\`,
      `  -d "$BODY"`,
    ].join('\n');
  }
  if (verification === 'shared_token') {
    return [
      `curl -X POST '${url}' \\`,
      `  -H 'Content-Type: application/json' \\`,
      `  -H 'X-Webhook-Token: ${s}' \\`,
      `  -d '{"hello":"world"}'`,
    ].join('\n');
  }
  return [`curl -X POST '${url}' \\`, `  -H 'Content-Type: application/json' \\`, `  -d '{"hello":"world"}'`].join(
    '\n',
  );
}

export function TriggerFormPanel({
  projectId,
  workflowId: fixedWorkflowId,
  workflows = [],
  columns,
  trackers = [],
  repositories = [],
  chatProviders = [],
  emailTriggersAvailable = false,
  projectName = null,
  editing,
  runAs = null,
  defaultKind,
  onClose,
  onSaved,
}: TriggerFormPanelProps) {
  const { currentUser } = usePage<SharedProps>().props;
  const isEdit = Boolean(editing);
  const editPred = editing?.filter_predicate ?? {};
  const editChat = editing && editing.kind === 'chat' ? chatFilterFromPredicate(editPred) : null;
  const editCondition =
    editing?.kind === 'webhook' || editing?.kind === 'email' ? conditionFromPredicate(editPred) : EMPTY_CONDITION;

  const [kind, setKind] = useState<TriggerKind>((editing?.kind ?? defaultKind) as TriggerKind);
  const [pickedWorkflowId, setPickedWorkflowId] = useState<string | null>(
    editing?.workflow_id?.toString() ?? (workflows.length === 1 ? workflows[0].id.toString() : null),
  );
  const workflowId = fixedWorkflowId ?? editing?.workflow_id ?? (pickedWorkflowId ? Number(pickedWorkflowId) : null);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // Set after a webhook is created: keeps the panel open on a success view showing
  // the request URL, secret, and a ready-to-run example cURL.
  const [created, setCreated] = useState<{ url: string; secret: string; verification: string } | null>(null);
  const [createdAddress, setCreatedAddress] = useState<string | null>(null);

  const [columnId, setColumnId] = useState<string | null>(
    editing?.board_column_id?.toString() ??
      (columns.find((c) => !c.boundWorkflowName) ?? columns[0])?.id?.toString() ??
      null,
  );
  const [mode, setMode] = useState(editing?.trigger_mode ?? 'auto');
  const [cooldown, setCooldown] = useState<number | string>(editing?.cooldown_seconds ?? 5);
  const [enabled, setEnabled] = useState(editing?.enabled ?? true);
  const [runAsId, setRunAsId] = useState<string | null>(() => {
    if (editing?.run_as_team) return teamValue(editing.run_as_team.id);
    if (editing) return editing.created_by ? userValue(editing.created_by.id) : null;
    return currentUser ? userValue(currentUser.id) : null;
  });

  const [chatProvider, setChatProvider] = useState(editing?.chat_provider ?? chatProviders[0]?.key ?? 'slack');
  const [chatChannelId, setChatChannelId] = useState<number | null>(editing?.chat_channel?.id ?? null);
  // Channels connected from this form, and the edited trigger's own: the page's list predates both.
  const [extraChannels, setExtraChannels] = useState<ChatConversationOption[]>(() =>
    editing?.chat_channel ? [conversationOption(editing.chat_channel)] : [],
  );
  const [submitted, setSubmitted] = useState(false);
  const [statusReporting, setStatusReporting] = useState(editing?.status_reporting ?? 'lifecycle');
  const [textContains, setTextContains] = useState(editChat?.value ?? '');
  const [textOp, setTextOp] = useState(editChat?.op ?? 'contains');
  const [chatCooldown, setChatCooldown] = useState<number | string>(editChat ? (editing?.cooldown_seconds ?? 0) : 0);
  const [chatEvent, setChatEvent] = useState<ChatEvent>(
    editing?.event_type === CHAT_ACTION_EVENT ? CHAT_ACTION_EVENT : CHAT_MESSAGE_EVENT,
  );
  const [chatAction, setChatAction] = useState<ChatActionValue>(() => chatActionValueFromTrigger(editing));

  const [verification, setVerification] = useState('shared_token');
  const [secret, setSecret] = useState('');
  const [condition, setCondition] = useState(editCondition);

  const [cron, setCron] = useState(editing?.schedule_config?.cron ?? '0 9 * * 1-5');
  const [timezone, setTimezone] = useState(editing?.schedule_config?.timezone ?? 'UTC');
  const [skipWhileRunning, setSkipWhileRunning] = useState(editing?.schedule_config?.skip_while_running ?? false);

  const [subjectPolicy, setSubjectPolicy] = useState(editing?.subject_policy ?? 'none');
  const [subjectColumnId, setSubjectColumnId] = useState<string | null>(
    editing?.subject_column_id?.toString() ?? columns[0]?.id?.toString() ?? null,
  );
  const [subjectTitleTemplate, setSubjectTitleTemplate] = useState(editing?.subject_title_template ?? '');
  const [trackerValue, setTrackerValue] = useState<TrackerTriggerValue>(() =>
    trackerValueFromTrigger(editing?.kind === 'tracker' ? editing : null, columns[0]?.id?.toString() ?? null),
  );
  const [pullRequestValue, setPullRequestValue] = useState<PullRequestTriggerValue>(() =>
    pullRequestValueFromTrigger(editing?.kind === 'pull_request' ? editing : null, columns[0]?.id?.toString() ?? null),
  );
  const [emailValue, setEmailValue] = useState<EmailTriggerValue>(() =>
    emailValueFromTrigger(editing?.kind === 'email' ? editing : null, columns[0]?.id?.toString() ?? null),
  );
  const [inbox, setInbox] = useState<EmailInbox | null>(editing?.email_inbox ?? null);
  const [inboxChanged, setInboxChanged] = useState(false);

  const columnData = columns.map((c) => ({ value: c.id.toString(), label: c.name }));
  const columnBindingData = columns.map((c) => ({
    value: c.id.toString(),
    label: c.boundWorkflowName ? `${c.name} (→ ${c.boundWorkflowName})` : c.name,
    disabled: Boolean(c.boundWorkflowName),
  }));
  const sessionOptions = [
    { value: 'none', label: 'None — project-level run' },
    { value: 'create_task', label: 'Create a task' },
  ];
  const cronDesc = describeCron(cron);
  const runsAsCreator = OFF_BOARD_KINDS.includes(kind);
  const runAsTeams = runAs?.teams ?? [];
  // A new trigger runs as whoever adds it, so creating one only offers a team instead.
  const canPickRunAs = runsAsCreator && Boolean(runAs?.editable) && (isEdit || runAsTeams.length > 0);
  const pickedTeamId = parseRunAs(runAsId, 'team');
  // A new trigger starts switched on, and a chat trigger is only on with a channel.
  const channelMissing = kind === 'chat' && chatChannelId === null && (!isEdit || enabled);
  const buttonClick = kind === 'chat' && chatEvent === CHAT_ACTION_EVENT;
  const actionIdMissing = buttonClick && !chatAction.actionId.trim();
  const slackMissing = buttonClick && !isEdit && !chatProviders.some((p) => p.key === 'slack');
  const emailInvalid = kind === 'email' && Boolean(allowedSendersError(emailValue, false));
  const emailSendersMissing = kind === 'email' && Boolean(allowedSendersError(emailValue, true));
  const cannotSubmit = (kind === 'schedule' && !cronDesc.ok) || slackMissing || emailInvalid;

  const channelConnected = (channel: ChatChannel) => {
    setExtraChannels((prev) => [...prev.filter((c) => c.id !== channel.id), conversationOption(channel)]);
    if (channel.provider === chatProvider) setChatChannelId(channel.id);
  };

  const submit = useCallback(async () => {
    if (!workflowId) {
      setError('Choose the workflow this trigger starts');
      return;
    }
    setSubmitted(true);
    if (channelMissing || actionIdMissing || emailSendersMissing) return;
    setSaving(true);
    setError(null);
    const trigger: Record<string, unknown> = isEdit ? {} : { kind };

    if (kind === 'column') {
      if (!isEdit) trigger.board_column_id = columnId;
      trigger.trigger_mode = mode;
      trigger.cooldown_seconds = cooldown;
    } else if (kind === 'tracker') {
      Object.assign(trigger, trackerTriggerPayload(trackerValue, isEdit));
      if (isEdit) trigger.enabled = enabled;
    } else if (kind === 'pull_request') {
      Object.assign(trigger, pullRequestTriggerPayload(pullRequestValue, isEdit));
      if (isEdit) trigger.enabled = enabled;
    } else if (kind === 'email') {
      Object.assign(trigger, emailTriggerPayload(emailValue, isEdit));
      trigger.filter_predicate = emailFilterPredicate(condition);
      trigger.enabled = enabled;
    } else {
      const filter: Record<string, unknown> = {};
      if (kind === 'chat') {
        Object.assign(filter, chatConditionsKept(editing?.filter_predicate ?? {}));
        filter.provider = chatProvider;
        if (buttonClick) {
          Object.assign(filter, chatActionConditions(chatAction));
          if (!isEdit) trigger.event_type = CHAT_ACTION_EVENT;
          trigger.clickable_by = chatAction.clickableBy;
          trigger.lock_buttons = chatAction.lockButtons;
        } else if (textContains.trim()) {
          filter.text = { op: textOp, value: textContains.trim() };
        }
        if (!isEdit) trigger.chat_provider = chatProvider;
        trigger.chat_channel_id = chatChannelId;
        trigger.status_reporting = statusReporting;
        trigger.cooldown_seconds = buttonClick || chatCooldown === '' ? 0 : chatCooldown;
      } else if (kind === 'webhook') {
        if (!isEdit) {
          trigger.verification_strategy = verification;
          if (secret.trim()) trigger.secret = secret.trim();
        }
        Object.assign(filter, conditionPredicate(condition));
      } else if (kind === 'schedule') {
        trigger.schedule_config = {
          cron: cron.trim(),
          timezone: timezone.trim() || 'UTC',
          skip_while_running: skipWhileRunning,
        };
      }
      trigger.filter_predicate = filter;
      trigger.subject_policy = subjectPolicy;
      if (subjectPolicy !== 'none') {
        trigger.subject_column_id = subjectColumnId;
        if (subjectTitleTemplate.trim()) trigger.subject_title_template = subjectTitleTemplate.trim();
      }
      if (isEdit) trigger.enabled = enabled;
    }

    if (canPickRunAs) Object.assign(trigger, runAsPayload(runAsId, editing));

    try {
      let res: Response;
      if (isEdit && editing) {
        const url = apiV1ProjectWorkflowTriggerPath(
          projectId,
          workflowId,
          editing.id,
          kind === 'column' ? { kind: 'column' } : {},
        );
        res = await apiFetch(url, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ trigger }),
        });
      } else {
        res = await apiFetch(apiV1ProjectWorkflowTriggersPath(projectId, workflowId), {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ trigger }),
        });
      }
      if (!res.ok) {
        const data = await res.json().catch(() => ({}));
        setError(errorMessage(data) ?? 'Failed to save trigger');
        return;
      }
      if (!isEdit && kind === 'webhook') {
        const data = await res.json().catch(() => ({}));
        if (data.webhook_url) {
          setCreated({
            url: data.webhook_url,
            secret: data.webhook_secret ?? '',
            verification: data.verification_strategy ?? verification,
          });
          return;
        }
      }
      if (!isEdit && kind === 'email') {
        const data = await res.json().catch(() => ({}));
        if (data.email_inbox?.address) {
          setCreatedAddress(data.email_inbox.address);
          return;
        }
      }
      onSaved();
    } finally {
      setSaving(false);
    }
  }, [
    isEdit,
    editing,
    kind,
    columnId,
    mode,
    cooldown,
    enabled,
    chatProvider,
    chatChannelId,
    channelMissing,
    statusReporting,
    textContains,
    textOp,
    chatCooldown,
    buttonClick,
    actionIdMissing,
    emailSendersMissing,
    chatAction,
    verification,
    secret,
    condition,
    cron,
    timezone,
    skipWhileRunning,
    subjectPolicy,
    subjectColumnId,
    subjectTitleTemplate,
    trackerValue,
    pullRequestValue,
    emailValue,
    canPickRunAs,
    runAsId,
    projectId,
    workflowId,
    onSaved,
  ]);

  // Once a webhook or an email trigger has been created, or an address changed, the server
  // already holds it, so dismissing the panel via ✕ or Done must still refresh the list.
  const dismiss = created || createdAddress || inboxChanged ? onSaved : onClose;

  const values = JSON.stringify({
    kind,
    pickedWorkflowId,
    columnId,
    mode,
    cooldown,
    enabled,
    chatProvider,
    chatChannelId,
    statusReporting,
    textContains,
    textOp,
    chatCooldown,
    chatEvent,
    chatAction,
    verification,
    secret,
    condition,
    cron,
    timezone,
    skipWhileRunning,
    subjectPolicy,
    subjectColumnId,
    subjectTitleTemplate,
    trackerValue,
    pullRequestValue,
    emailValue,
    runAsId,
  });
  const [initialValues] = useState(values);
  const requestClose = useUnsavedChanges({
    dirty: values !== initialValues && !created && !createdAddress,
    saving,
    onClose: dismiss,
  });

  // On create the trigger is recorded as the signed-in user; on edit it keeps
  // the one it was given unless an admin picks another.
  const creatorName = isEdit ? (editing?.created_by?.name ?? null) : (currentUser?.name ?? null);
  const runAsTeamName = runsAsCreator && isEdit ? (editing?.run_as_team?.name ?? null) : null;
  const self = currentUser ? { id: currentUser.id, name: currentUser.name } : null;
  const runAsData = runAsSelectData(
    isEdit ? (runAs?.members ?? []) : [],
    isEdit ? (editing?.created_by ?? null) : self,
    runAsTeams,
    editing?.run_as_team ?? null,
  );
  // A missing creator only blocks the off-board kinds; on a column trigger it is
  // just an unknown, so it is not flagged red.
  const creatorTone = creatorName ? null : runsAsCreator ? 'var(--app-danger-fg)' : 'var(--app-text-tertiary)';
  const creatorHint = runAsHint({
    team: canPickRunAs ? pickedTeamId !== null : runAsTeamName !== null,
    picking: canPickRunAs && isEdit,
    someone: canPickRunAs && isEdit ? Boolean(runAsId) : Boolean(creatorName),
    runsAsCreator,
  });

  const kindChoices = triggerKindOptions(projectId, { trackers, repositories, chatProviders, emailTriggersAvailable });
  const kindOptions = kindChoices.map((o) => ({ value: o.kind, label: o.label, disabled: Boolean(o.blocker) }));

  return (
    <>
      {/* Scrim */}
      <div
        data-testid="trigger-form-scrim"
        style={{
          position: 'fixed',
          inset: 0,
          background: 'rgba(0,0,0,0.45)',
          zIndex: 90,
        }}
      />

      {/* Panel */}
      <div
        style={{
          position: 'fixed',
          top: 0,
          right: 0,
          bottom: 0,
          width: 480,
          maxWidth: '92vw',
          background: 'var(--app-bg-paper)',
          borderLeft: '1px solid var(--app-border-default)',
          zIndex: 91,
          display: 'flex',
          flexDirection: 'column',
          overflow: 'hidden',
        }}
      >
        {/* Header */}
        <div
          style={{
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            padding: '16px 24px',
            borderBottom: '1px solid var(--app-border-default)',
            flexShrink: 0,
          }}
        >
          <div style={{ fontSize: 16, fontWeight: 600, color: 'var(--app-text-primary)' }}>
            {isEdit ? 'Edit trigger' : 'Add trigger'}
          </div>
          <button
            onClick={requestClose}
            title="Close"
            style={{
              background: 'none',
              border: 'none',
              cursor: 'pointer',
              color: 'var(--app-text-tertiary)',
              padding: 6,
              borderRadius: 4,
              display: 'flex',
              transition: 'all 0.12s',
            }}
            onMouseEnter={(e) => {
              (e.currentTarget as HTMLElement).style.color = 'var(--app-text-primary)';
              (e.currentTarget as HTMLElement).style.background = 'var(--app-bg-hover)';
            }}
            onMouseLeave={(e) => {
              (e.currentTarget as HTMLElement).style.color = 'var(--app-text-tertiary)';
              (e.currentTarget as HTMLElement).style.background = 'none';
            }}
          >
            <IconX size={16} />
          </button>
        </div>

        {created ? (
          <WebhookCreatedView created={created} onDone={onSaved} />
        ) : createdAddress ? (
          <EmailCreatedView address={createdAddress} onDone={onSaved} />
        ) : (
          <>
            {/* Body */}
            <div style={{ flex: 1, overflowY: 'auto', padding: 24 }}>
              {fixedWorkflowId === undefined && (
                <div style={{ marginBottom: 16 }}>
                  {isEdit ? (
                    <>
                      <label
                        style={{
                          fontSize: 13,
                          fontWeight: 500,
                          color: 'var(--app-text-primary)',
                          display: 'block',
                          marginBottom: 5,
                        }}
                      >
                        Workflow
                      </label>
                      <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                        <span style={{ fontSize: 13, color: 'var(--app-text-primary)' }}>
                          {editing?.workflow_name ?? 'Unknown workflow'}
                        </span>
                        <IconLock size={12} style={{ color: 'var(--app-text-tertiary)' }} />
                      </div>
                    </>
                  ) : (
                    <Select
                      label="Workflow"
                      placeholder="The workflow this trigger starts"
                      data={workflows.map((w) => ({ value: w.id.toString(), label: w.name }))}
                      value={pickedWorkflowId}
                      onChange={setPickedWorkflowId}
                      searchable
                      allowDeselect={false}
                    />
                  )}
                </div>
              )}

              {/* Trigger type */}
              <div style={{ marginBottom: 16 }}>
                <label
                  style={{
                    fontSize: 13,
                    fontWeight: 500,
                    color: 'var(--app-text-primary)',
                    display: 'block',
                    marginBottom: 5,
                  }}
                >
                  Trigger type
                </label>
                {isEdit ? (
                  <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                    <span style={{ fontSize: 13, color: 'var(--app-text-primary)' }}>
                      {kindOptions.find((o) => o.value === kind)?.label ?? kind}
                    </span>
                    <IconLock size={12} style={{ color: 'var(--app-text-tertiary)' }} />
                    <span style={{ fontSize: 12, color: 'var(--app-text-tertiary)' }}>Type is locked when editing</span>
                  </div>
                ) : (
                  <Select
                    data={kindOptions}
                    value={kind}
                    onChange={(v) => setKind((v as TriggerKind) ?? 'column')}
                    allowDeselect={false}
                    renderOption={({ option }) => {
                      const blocker = kindChoices.find((o) => o.kind === option.value)?.blocker;
                      if (!blocker) return option.label;
                      return (
                        <div>
                          <div style={{ color: 'var(--app-text-tertiary)' }}>{option.label}</div>
                          <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 2 }}>
                            {blockerText(blocker)}
                          </div>
                        </div>
                      );
                    }}
                    classNames={{ option: classes.kindOption }}
                    maxDropdownHeight={420}
                    styles={{
                      input: {
                        background: 'var(--app-bg-paper)',
                        border: '1px solid var(--app-border-default)',
                        borderRadius: 5,
                        fontSize: 13,
                      },
                    }}
                  />
                )}
              </div>

              <div style={{ marginBottom: 16 }}>
                <label
                  htmlFor={canPickRunAs ? 'trigger-run-as' : undefined}
                  style={{
                    fontSize: 13,
                    fontWeight: 500,
                    color: 'var(--app-text-primary)',
                    display: 'block',
                    marginBottom: 5,
                  }}
                >
                  {runsAsCreator ? 'Runs as' : 'Created by'}
                </label>
                {canPickRunAs ? (
                  <Select
                    id="trigger-run-as"
                    data={runAsData}
                    value={runAsId}
                    onChange={(v) => v && setRunAsId(v)}
                    placeholder={runAsTeams.length > 0 ? 'Pick a project member or team' : 'Pick a project member'}
                    searchable
                    allowDeselect={false}
                    leftSection={pickedTeamId !== null ? <IconUsers size={13} /> : <IconUser size={13} />}
                    styles={{
                      input: {
                        background: 'var(--app-bg-paper)',
                        border: '1px solid var(--app-border-default)',
                        borderRadius: 5,
                        fontSize: 13,
                      },
                    }}
                  />
                ) : (
                  <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                    {runAsTeamName ? (
                      <IconUsers size={13} style={{ color: 'var(--app-text-tertiary)' }} />
                    ) : (
                      <IconUser size={13} style={{ color: creatorTone ?? 'var(--app-text-tertiary)' }} />
                    )}
                    <span
                      style={{
                        fontSize: 13,
                        color: runAsTeamName ? 'var(--app-text-primary)' : (creatorTone ?? 'var(--app-text-primary)'),
                      }}
                    >
                      {runAsTeamName ? `Team ${runAsTeamName}` : (creatorName ?? 'Unknown')}
                    </span>
                    <IconLock size={12} style={{ color: 'var(--app-text-tertiary)' }} />
                  </div>
                )}
                <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4 }}>{creatorHint}</div>
              </div>

              {/* Column fields */}
              {kind === 'column' && (
                <>
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Column
                    </label>
                    <Select
                      data={columnBindingData}
                      value={columnId}
                      onChange={setColumnId}
                      placeholder="Pick a column"
                      searchable
                      disabled={isEdit}
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                  </div>
                  <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 12, marginTop: 16 }}>
                    <div>
                      <label
                        style={{
                          fontSize: 13,
                          fontWeight: 500,
                          color: 'var(--app-text-primary)',
                          display: 'block',
                          marginBottom: 6,
                        }}
                      >
                        Mode
                      </label>
                      <SegmentedControl
                        aria-label="Mode"
                        value={mode}
                        onChange={setMode}
                        data={[
                          { value: 'auto', label: 'Auto' },
                          { value: 'manual', label: 'Manual' },
                        ]}
                      />
                    </div>
                    <div>
                      <label
                        style={{
                          fontSize: 13,
                          fontWeight: 500,
                          color: 'var(--app-text-primary)',
                          display: 'block',
                          marginBottom: 5,
                        }}
                      >
                        Cooldown (s)
                      </label>
                      <NumberInput
                        value={cooldown}
                        onChange={setCooldown}
                        min={0}
                        styles={{
                          input: {
                            background: 'var(--app-bg-paper)',
                            border: '1px solid var(--app-border-default)',
                            borderRadius: 5,
                            fontSize: 13,
                          },
                        }}
                      />
                    </div>
                  </div>
                </>
              )}

              {/* Schedule fields */}
              {kind === 'schedule' && (
                <>
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Cron
                    </label>
                    <div style={{ fontSize: 12, color: 'var(--app-text-secondary)', marginBottom: 6, lineHeight: 1.5 }}>
                      minute · hour · day-of-month · month · day-of-week
                    </div>
                    <TextInput
                      placeholder="0 9 * * 1-5"
                      value={cron}
                      onChange={(e) => setCron(e.currentTarget.value)}
                      error={cron.trim() && !cronDesc.ok ? 'Invalid cron' : undefined}
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                    <div
                      style={{
                        fontSize: 12,
                        color: cronDesc.ok ? 'var(--mantine-color-green-6)' : 'var(--app-text-tertiary)',
                        marginTop: 6,
                      }}
                    >
                      {cronDesc.ok ? `Runs: ${cronDesc.text}` : cronDesc.text}
                    </div>
                  </div>
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Timezone
                    </label>
                    <Select
                      data={TIMEZONE_OPTIONS}
                      value={timezone}
                      onChange={(v) => setTimezone(v ?? 'UTC')}
                      searchable
                      nothingFoundMessage="No timezone"
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                  </div>
                  <div style={{ marginBottom: 12 }}>
                    <Checkbox
                      label="Skip while the last run is still going"
                      checked={skipWhileRunning}
                      onChange={(e) => setSkipWhileRunning(e.currentTarget.checked)}
                    />
                    <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4, lineHeight: 1.5 }}>
                      When it is time to run and the run this trigger started before has not ended, nothing starts until
                      the next time. Left off, a new run starts on time even if the one before is still going.
                    </div>
                  </div>
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Subject (what the run is about)
                    </label>
                    <Select
                      data={sessionOptions}
                      value={subjectPolicy}
                      onChange={(v) => setSubjectPolicy(v ?? 'none')}
                      allowDeselect={false}
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                  </div>
                  {subjectPolicy !== 'none' && (
                    <>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task column
                        </label>
                        <Select
                          data={columnData}
                          value={subjectColumnId}
                          onChange={setSubjectColumnId}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task title template
                        </label>
                        <TextInput
                          placeholder="webhook.received — {{date}}"
                          value={subjectTitleTemplate}
                          onChange={(e) => setSubjectTitleTemplate(e.currentTarget.value)}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                    </>
                  )}
                </>
              )}

              {kind === 'tracker' && (
                <TrackerTriggerFields
                  projectId={projectId}
                  trackers={trackers}
                  columns={columnData}
                  value={trackerValue}
                  isEdit={isEdit}
                  onChange={setTrackerValue}
                />
              )}

              {kind === 'pull_request' && (
                <PullRequestTriggerFields
                  repositories={repositories}
                  columns={columnData}
                  value={pullRequestValue}
                  isEdit={isEdit}
                  onChange={setPullRequestValue}
                />
              )}

              {/* Chat fields */}
              {kind === 'chat' && (
                <>
                  <ChatChannelFields
                    projectId={projectId}
                    triggerId={editing && editing.chat_provider === chatProvider ? editing.id : undefined}
                    providers={buttonClick && isEdit ? chatProviders.filter((p) => p.key === 'slack') : chatProviders}
                    slackOnly={buttonClick}
                    provider={chatProvider}
                    onProviderChange={(key) => {
                      setChatProvider(key);
                      setChatChannelId(null);
                      if (key !== 'slack') setChatEvent(CHAT_MESSAGE_EVENT);
                    }}
                    extraChannels={extraChannels}
                    channelId={chatChannelId}
                    onChannelChange={setChatChannelId}
                    onChannelConnected={channelConnected}
                    error={submitted && channelMissing ? 'Choose the channel this trigger listens to' : null}
                    isEdit={isEdit}
                  />
                  {chatProvider === 'slack' && (
                    <div style={{ marginBottom: 12 }}>
                      {isEdit ? (
                        <>
                          <label
                            style={{
                              fontSize: 13,
                              fontWeight: 500,
                              color: 'var(--app-text-primary)',
                              display: 'block',
                              marginBottom: 5,
                            }}
                          >
                            Starts on
                          </label>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                            <span style={{ fontSize: 13, color: 'var(--app-text-primary)' }}>
                              {CHAT_EVENT_OPTIONS.find((o) => o.value === chatEvent)?.label}
                            </span>
                            <IconLock size={12} style={{ color: 'var(--app-text-tertiary)' }} />
                          </div>
                        </>
                      ) : (
                        <Radio.Group label="Starts on" value={chatEvent} onChange={(v) => setChatEvent(v as ChatEvent)}>
                          <Stack gap={6} mt={6}>
                            {CHAT_EVENT_OPTIONS.map((o) => (
                              <Radio key={o.value} value={o.value} label={o.label} />
                            ))}
                          </Stack>
                        </Radio.Group>
                      )}
                    </div>
                  )}
                  {buttonClick ? (
                    <ChatActionTriggerFields
                      value={chatAction}
                      actionIdError={
                        submitted && actionIdMissing
                          ? 'Enter the action_id of the button this trigger listens for'
                          : null
                      }
                      onChange={setChatAction}
                    />
                  ) : (
                    <>
                      <div style={{ display: 'grid', gridTemplateColumns: '150px 1fr', gap: 12 }}>
                        <div>
                          <label
                            style={{
                              fontSize: 13,
                              fontWeight: 500,
                              color: 'var(--app-text-primary)',
                              display: 'block',
                              marginBottom: 5,
                            }}
                          >
                            Text match
                          </label>
                          <Select
                            data={[
                              { value: 'contains', label: 'contains' },
                              { value: 'eq', label: 'equals' },
                              { value: 'regex', label: 'regex' },
                              { value: 'starts_with', label: 'starts with' },
                            ]}
                            value={textOp}
                            onChange={(v) => setTextOp(v ?? 'contains')}
                            allowDeselect={false}
                            styles={{
                              input: {
                                background: 'var(--app-bg-paper)',
                                border: '1px solid var(--app-border-default)',
                                borderRadius: 5,
                                fontSize: 13,
                              },
                            }}
                          />
                        </div>
                        <div>
                          <label
                            style={{
                              fontSize: 13,
                              fontWeight: 500,
                              color: 'var(--app-text-primary)',
                              display: 'block',
                              marginBottom: 5,
                            }}
                          >
                            Pattern
                          </label>
                          <TextInput
                            placeholder="ship it (optional)"
                            value={textContains}
                            onChange={(e) => setTextContains(e.currentTarget.value)}
                            styles={{
                              input: {
                                background: 'var(--app-bg-paper)',
                                border: '1px solid var(--app-border-default)',
                                borderRadius: 5,
                                fontSize: 13,
                              },
                            }}
                          />
                        </div>
                      </div>
                      <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4, marginBottom: 12 }}>
                        Matched against the message after the @mention, ignoring case. @mention help lists the commands
                        of a conversation. The words help and connect can&apos;t be used as a pattern.
                      </div>
                      <div style={{ marginBottom: 12 }}>
                        <NumberInput
                          label="Cooldown (s)"
                          description="After a run starts, matching mentions start nothing for this long. 0 starts a run for every matching mention."
                          value={chatCooldown}
                          onChange={setChatCooldown}
                          min={0}
                          styles={{
                            label: { fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)', marginBottom: 5 },
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                    </>
                  )}
                  <div style={{ marginBottom: 12 }}>
                    <Select
                      label="Report back in the thread"
                      data={[
                        { value: 'lifecycle', label: 'A status card that follows the run' },
                        { value: 'failures', label: 'Only when a run fails' },
                        { value: 'none', label: 'Nothing' },
                      ]}
                      value={statusReporting}
                      onChange={(v) => setStatusReporting(v ?? 'lifecycle')}
                      allowDeselect={false}
                    />
                  </div>
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Subject (what the run is about)
                    </label>
                    <Select
                      data={sessionOptions}
                      value={subjectPolicy}
                      onChange={(v) => setSubjectPolicy(v ?? 'none')}
                      allowDeselect={false}
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                  </div>
                  {subjectPolicy !== 'none' && (
                    <>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task column
                        </label>
                        <Select
                          data={columnData}
                          value={subjectColumnId}
                          onChange={setSubjectColumnId}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task title template
                        </label>
                        <TextInput
                          placeholder={`${chatEvent} — {{date}}`}
                          value={subjectTitleTemplate}
                          onChange={(e) => setSubjectTitleTemplate(e.currentTarget.value)}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                    </>
                  )}
                </>
              )}

              {/* Webhook fields */}
              {kind === 'webhook' && (
                <>
                  {!isEdit && (
                    <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 12, marginBottom: 12 }}>
                      <div>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Verification
                        </label>
                        <Select
                          data={[
                            { value: 'shared_token', label: 'Shared token' },
                            { value: 'hmac_sha256', label: 'HMAC SHA-256' },
                            { value: 'none', label: 'None — anyone with the URL can run this workflow' },
                          ]}
                          value={verification}
                          onChange={(v) => setVerification(v ?? 'shared_token')}
                          allowDeselect={false}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                      <div>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Secret
                        </label>
                        <PasswordInput
                          placeholder="generated if left blank"
                          value={secret}
                          onChange={(e) => setSecret(e.currentTarget.value)}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                    </div>
                  )}
                  <ConditionFields
                    value={condition}
                    onChange={setCondition}
                    fieldPlaceholder="ref"
                    valuePlaceholder="refs/heads/main"
                  />
                  <div style={{ marginBottom: 12 }}>
                    <label
                      style={{
                        fontSize: 13,
                        fontWeight: 500,
                        color: 'var(--app-text-primary)',
                        display: 'block',
                        marginBottom: 5,
                      }}
                    >
                      Subject (what the run is about)
                    </label>
                    <Select
                      data={sessionOptions}
                      value={subjectPolicy}
                      onChange={(v) => setSubjectPolicy(v ?? 'none')}
                      allowDeselect={false}
                      styles={{
                        input: {
                          background: 'var(--app-bg-paper)',
                          border: '1px solid var(--app-border-default)',
                          borderRadius: 5,
                          fontSize: 13,
                        },
                      }}
                    />
                  </div>
                  {subjectPolicy !== 'none' && (
                    <>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task column
                        </label>
                        <Select
                          data={columnData}
                          value={subjectColumnId}
                          onChange={setSubjectColumnId}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                      <div style={{ marginBottom: 12 }}>
                        <label
                          style={{
                            fontSize: 13,
                            fontWeight: 500,
                            color: 'var(--app-text-primary)',
                            display: 'block',
                            marginBottom: 5,
                          }}
                        >
                          Task title template
                        </label>
                        <TextInput
                          placeholder="webhook.received — {{date}}"
                          value={subjectTitleTemplate}
                          onChange={(e) => setSubjectTitleTemplate(e.currentTarget.value)}
                          styles={{
                            input: {
                              background: 'var(--app-bg-paper)',
                              border: '1px solid var(--app-border-default)',
                              borderRadius: 5,
                              fontSize: 13,
                            },
                          }}
                        />
                      </div>
                    </>
                  )}
                </>
              )}

              {kind === 'email' && (
                <>
                  <EmailTriggerFields
                    value={emailValue}
                    onChange={setEmailValue}
                    columns={columnData}
                    isEdit={isEdit}
                    submitted={submitted}
                    projectName={projectName}
                    address={
                      editing && workflowId ? (
                        <EmailAddressField
                          projectId={projectId}
                          workflowId={workflowId}
                          triggerId={editing.id}
                          inbox={inbox}
                          onInboxChange={(changed) => {
                            setInbox(changed);
                            setInboxChanged(true);
                          }}
                        />
                      ) : null
                    }
                  />
                  <ConditionFields
                    value={condition}
                    onChange={setCondition}
                    fieldPlaceholder="email.subject"
                    valuePlaceholder="invoice"
                    fieldSuggestions={EMAIL_FILTER_FIELDS}
                  />
                </>
              )}

              {/* Enabled toggle for edit mode (non-column) */}
              {isEdit && kind !== 'column' && (
                <div style={{ borderTop: '1px solid var(--app-border-default)', paddingTop: 12, marginTop: 4 }}>
                  <Switch
                    label="Trigger enabled"
                    checked={enabled}
                    onChange={(e) => setEnabled(e.currentTarget.checked)}
                  />
                  <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4 }}>
                    Turn this off to pause the trigger. While it is off nothing it listens for starts a run, and what
                    arrives in the meantime is not run when you turn it back on.
                  </div>
                </div>
              )}

              {kind === 'email' && editing && workflowId !== null && (
                <RecentEmails projectId={projectId} workflowId={workflowId} triggerId={editing.id} />
              )}

              {error && <div style={{ fontSize: 12, color: 'var(--mantine-color-red-6)', marginTop: 8 }}>{error}</div>}
            </div>

            {/* Footer */}
            <div
              style={{
                display: 'flex',
                justifyContent: 'flex-end',
                gap: 10,
                padding: '16px 24px',
                borderTop: '1px solid var(--app-border-default)',
                flexShrink: 0,
              }}
            >
              <button
                onClick={requestClose}
                style={{
                  background: 'none',
                  border: '1px solid var(--app-border-default)',
                  borderRadius: 6,
                  padding: '8px 16px',
                  fontSize: 13,
                  fontWeight: 500,
                  color: 'var(--app-text-secondary)',
                  cursor: 'pointer',
                  fontFamily: 'inherit',
                  transition: 'all 0.12s',
                }}
                onMouseEnter={(e) => {
                  (e.currentTarget as HTMLElement).style.color = 'var(--app-text-primary)';
                  (e.currentTarget as HTMLElement).style.background = 'var(--app-bg-hover)';
                }}
                onMouseLeave={(e) => {
                  (e.currentTarget as HTMLElement).style.color = 'var(--app-text-secondary)';
                  (e.currentTarget as HTMLElement).style.background = 'none';
                }}
              >
                Cancel
              </button>
              <button
                onClick={submit}
                disabled={saving || !workflowId || cannotSubmit}
                style={{
                  background: saving || cannotSubmit ? 'var(--app-action-selected)' : 'var(--app-primary)',
                  border: 'none',
                  borderRadius: 6,
                  padding: '8px 16px',
                  fontSize: 13,
                  fontWeight: 600,
                  color: saving || cannotSubmit ? 'var(--app-accent-muted)' : 'var(--app-on-primary)',
                  cursor: saving || cannotSubmit ? 'not-allowed' : 'pointer',
                  fontFamily: 'inherit',
                  transition: 'all 0.12s',
                }}
              >
                {saving ? 'Saving…' : isEdit ? 'Update trigger' : 'Add trigger'}
              </button>
            </div>
          </>
        )}
      </div>
    </>
  );
}

function CopyRow({ label, value }: { label: string; value: string }) {
  return (
    <div style={{ marginBottom: 12 }}>
      <div style={{ fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)', marginBottom: 5 }}>{label}</div>
      <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
        <div
          style={{
            flex: 1,
            fontSize: 12,
            fontFamily: 'var(--app-font-mono)',
            color: 'var(--app-text-secondary)',
            overflow: 'hidden',
            textOverflow: 'ellipsis',
            whiteSpace: 'nowrap',
          }}
        >
          {value}
        </div>
        <CopyButton value={value}>
          {({ copied, copy }) => (
            <Button
              size="compact-xs"
              variant="light"
              onClick={copy}
              leftSection={copied ? <IconCheck size={12} /> : <IconCopy size={12} />}
            >
              {copied ? 'Copied' : 'Copy'}
            </Button>
          )}
        </CopyButton>
      </div>
    </div>
  );
}

function WebhookCreatedView({
  created,
  onDone,
}: {
  created: { url: string; secret: string; verification: string };
  onDone: () => void;
}) {
  const curl = buildWebhookCurl(created.url, created.secret, created.verification);
  const authLabel =
    created.verification === 'none'
      ? 'no auth'
      : created.verification === 'hmac_sha256'
        ? 'HMAC SHA-256'
        : 'shared token';

  return (
    <>
      <div style={{ flex: 1, overflowY: 'auto', padding: 24 }}>
        <div style={{ fontSize: 14, fontWeight: 600, color: 'var(--app-text-primary)', marginBottom: 4 }}>
          Webhook trigger created
        </div>
        <div style={{ fontSize: 12, color: 'var(--app-text-secondary)', marginBottom: 16, lineHeight: 1.5 }}>
          Point your source at this URL. It is an idempotent start API for this workflow.
        </div>
        <CopyRow label="Request URL" value={created.url} />
        {created.secret && <CopyRow label="Secret" value={created.secret} />}
        <div style={{ marginBottom: 12 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 5 }}>
            <div style={{ fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)' }}>
              Example request ({authLabel})
            </div>
            <CopyButton value={curl}>
              {({ copied, copy }) => (
                <Button
                  size="compact-xs"
                  variant="light"
                  onClick={copy}
                  leftSection={copied ? <IconCheck size={12} /> : <IconCopy size={12} />}
                >
                  {copied ? 'Copied' : 'Copy curl'}
                </Button>
              )}
            </CopyButton>
          </div>
          <pre
            style={{
              fontSize: 12,
              fontFamily: 'var(--app-font-mono)',
              whiteSpace: 'pre',
              overflowX: 'auto',
              background: 'var(--app-bg-paper)',
              border: '1px solid var(--app-border-default)',
              padding: 8,
              borderRadius: 6,
              margin: 0,
              color: 'var(--app-text-primary)',
            }}
          >
            {curl}
          </pre>
        </div>
        <div style={{ fontSize: 12, color: 'var(--app-text-secondary)' }}>
          Runs the workflow as you — the trigger&apos;s creator.
        </div>
      </div>
      <div
        style={{
          display: 'flex',
          justifyContent: 'flex-end',
          gap: 10,
          padding: '16px 24px',
          borderTop: '1px solid var(--app-border-default)',
          flexShrink: 0,
        }}
      >
        <button
          onClick={onDone}
          style={{
            background: 'var(--app-primary)',
            border: 'none',
            borderRadius: 6,
            padding: '8px 16px',
            fontSize: 13,
            fontWeight: 600,
            color: 'var(--app-on-primary)',
            cursor: 'pointer',
            fontFamily: 'inherit',
          }}
        >
          Done
        </button>
      </div>
    </>
  );
}

function EmailCreatedView({ address, onDone }: { address: string; onDone: () => void }) {
  return (
    <>
      <div style={{ flex: 1, overflowY: 'auto', padding: 24 }}>
        <div style={{ fontSize: 14, fontWeight: 600, color: 'var(--app-text-primary)', marginBottom: 4 }}>
          Email trigger created
        </div>
        <div style={{ fontSize: 12, color: 'var(--app-text-secondary)', marginBottom: 16, lineHeight: 1.5 }}>
          An email to this address starts the workflow. Edit the trigger to change the address or see the emails that
          reached it.
        </div>
        <CopyRow label="Address" value={address} />
      </div>
      <div
        style={{
          display: 'flex',
          justifyContent: 'flex-end',
          gap: 10,
          padding: '16px 24px',
          borderTop: '1px solid var(--app-border-default)',
          flexShrink: 0,
        }}
      >
        <button
          onClick={onDone}
          style={{
            background: 'var(--app-primary)',
            border: 'none',
            borderRadius: 6,
            padding: '8px 16px',
            fontSize: 13,
            fontWeight: 600,
            color: 'var(--app-on-primary)',
            cursor: 'pointer',
            fontFamily: 'inherit',
          }}
        >
          Done
        </button>
      </div>
    </>
  );
}

const TEAM_HINT = 'Each run goes to one member of the team, picked by its strategy.';

function runAsHint({
  team,
  picking,
  someone,
  runsAsCreator,
}: {
  team: boolean;
  picking: boolean;
  someone: boolean;
  runsAsCreator: boolean;
}): string {
  if (team) return TEAM_HINT;
  if (picking) {
    return someone
      ? 'Unattended runs from this trigger belong to this user and use their agent and its limits. A change applies from the next run.'
      : 'Without someone to run as this trigger cannot start a run. Pick who its runs belong to.';
  }
  if (someone) {
    return runsAsCreator
      ? 'Unattended runs from this trigger belong to this user and use their credentials.'
      : 'Recorded when the trigger was added. The run itself belongs to whoever the card is on.';
  }
  return runsAsCreator
    ? 'Without a creator this trigger cannot start a run. An admin can pick who it runs as, or re-create it.'
    : 'This trigger was added before creators were recorded.';
}

const userValue = (id: number) => `user:${id}`;
const teamValue = (id: number) => `team:${id}`;

function parseRunAs(value: string | null, kind: 'user' | 'team'): number | null {
  const [prefix, id] = (value ?? '').split(':');
  return prefix === kind && id ? Number(id) : null;
}

// Only what changed: a team id, or a person — who replaces the team. Clearing a
// team without changing the person names the team as null.
function runAsPayload(value: string | null, editing: Trigger | null | undefined): Record<string, unknown> {
  const teamId = parseRunAs(value, 'team');
  const userId = parseRunAs(value, 'user');
  const currentTeamId = editing?.run_as_team?.id ?? null;
  if (teamId !== null) return teamId === currentTeamId ? {} : { run_as_team_id: teamId };
  if (userId === null || !editing) return {};

  const payload: Record<string, unknown> = {};
  if (userId !== editing.created_by?.id) payload.run_as_user_id = userId;
  if (currentTeamId !== null) payload.run_as_team_id = null;
  return payload;
}

// A member without an agent can't carry a run, so they are shown but can't be
// picked; a current Run as who can no longer carry runs stays visible as the value.
function runAsSelectData(
  members: RunAsOptions['members'],
  current: { id: number; name: string } | null,
  teams: RunAsTeam[],
  currentTeam: RunAsTeam | null,
): ComboboxData {
  const people: ComboboxItem[] = members.map((m) => ({
    value: userValue(m.id),
    label: m.agent_connected ? m.name : `${m.name} (no agent connected)`,
    disabled: !m.agent_connected,
  }));
  if (current && !members.some((m) => m.id === current.id)) {
    const usable = members.length === 0;
    people.unshift({
      value: userValue(current.id),
      label: usable ? current.name : `${current.name} (can't run this trigger)`,
      disabled: !usable,
    });
  }
  const teamItems: ComboboxItem[] = teams.map((t) => ({ value: teamValue(t.id), label: t.name }));
  if (currentTeam && !teams.some((t) => t.id === currentTeam.id)) {
    teamItems.unshift({ value: teamValue(currentTeam.id), label: currentTeam.name });
  }
  if (teamItems.length === 0) return people;

  return [
    { group: 'People', items: people },
    { group: 'Teams', items: teamItems },
  ];
}

interface ChatChannelFieldsProps {
  projectId: number;
  triggerId?: number;
  providers: ChatProviderOption[];
  slackOnly: boolean;
  provider: string;
  onProviderChange: (key: string) => void;
  extraChannels: ChatConversationOption[];
  channelId: number | null;
  onChannelChange: (id: number) => void;
  onChannelConnected: (channel: ChatChannel) => void;
  error: string | null;
  isEdit: boolean;
}

// Channel names repeat across the workspaces a company connected, so with more than one each channel shows its own.
function channelGroup(c: ChatConversationOption, severalWorkspaces: boolean): string | null {
  const own = c.kind === 'group' ? 'Group chats' : c.teamName;
  if (!severalWorkspaces || !c.workspace) return own;
  return own ? `${c.workspace} / ${own}` : c.workspace;
}

function channelOptions(channels: ChatConversationOption[]): ComboboxData {
  const ungrouped: ComboboxItem[] = [];
  const groups = new Map<string, ComboboxItem[]>();
  const severalWorkspaces = new Set(channels.map((c) => c.workspace)).size > 1;
  for (const c of channels) {
    const item = { value: String(c.id), label: c.label };
    const group = channelGroup(c, severalWorkspaces);
    if (group) groups.set(group, [...(groups.get(group) ?? []), item]);
    else ungrouped.push(item);
  }
  return [...ungrouped, ...[...groups.entries()].map(([group, items]) => ({ group, items }))];
}

// Which messenger, and the one channel in it the trigger listens to. Only
// channels connected to the company are offered: a channel is connected by
// posting a code in it, never by typing its id.
function ChatChannelFields({
  projectId,
  triggerId,
  providers,
  slackOnly,
  provider,
  onProviderChange,
  extraChannels,
  channelId,
  onChannelChange,
  onChannelConnected,
  error,
  isEdit,
}: ChatChannelFieldsProps) {
  const [connecting, setConnecting] = useState(false);
  const current = providers.find((p) => p.key === provider);
  const providerLabel = CHAT_PROVIDER_LABELS[provider] ?? provider;
  const providerData = providers.map((p) => ({ value: p.key, label: p.label }));
  if (!current) providerData.push({ value: provider, label: `${providerLabel} (not connected)` });

  const listed = current?.conversations ?? [];
  const channels = [
    ...listed,
    ...extraChannels.filter((c) => c.provider === provider && !listed.some((l) => l.id === c.id)),
  ];

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <Select
          label="Messenger"
          data={providerData}
          value={provider}
          onChange={(v) => v && onProviderChange(v)}
          allowDeselect={false}
          disabled={isEdit && providerData.length < 2}
        />
        {providers.length === 0 && (
          <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)', marginTop: 4 }}>
            {slackOnly
              ? 'Connect Slack on the Integrations page first.'
              : 'Connect Slack or Microsoft Teams on the Integrations page first.'}
          </div>
        )}
      </div>
      <div style={{ marginBottom: 12 }}>
        <Select
          label="Channel"
          description={
            channels.length > 0
              ? 'The one channel this trigger listens to. Only channels this project can use are listed.'
              : `No ${providerLabel} channel is connected for this project yet.`
          }
          placeholder={channels.length > 0 ? 'Choose a channel' : 'No channel connected yet'}
          data={channelOptions(channels)}
          value={channelId === null ? null : String(channelId)}
          onChange={(v) => v && onChannelChange(Number(v))}
          allowDeselect={false}
          searchable
          nothingFoundMessage={
            channels.length > 0 ? 'No channel matches' : 'Connect a new channel with the button below'
          }
          error={error}
        />
        {current && (
          <Button
            variant="subtle"
            size="compact-sm"
            mt={6}
            leftSection={<IconPlus size={14} />}
            onClick={() => setConnecting(true)}
          >
            Connect a new channel…
          </Button>
        )}
      </div>
      {current && (
        <ConnectChannelModal
          projectId={projectId}
          provider={provider}
          triggerId={triggerId}
          opened={connecting}
          onClose={() => setConnecting(false)}
          onConnected={onChannelConnected}
        />
      )}
    </>
  );
}
