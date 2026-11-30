import type { Trigger } from './types';

export const CHAT_MESSAGE_EVENT = 'chat.message';
export const CHAT_ACTION_EVENT = 'chat.action';

export type ChatEvent = typeof CHAT_MESSAGE_EVENT | typeof CHAT_ACTION_EVENT;

export const CHAT_EVENT_OPTIONS: { value: ChatEvent; label: string }[] = [
  { value: CHAT_MESSAGE_EVENT, label: 'A message mentioning the bot' },
  { value: CHAT_ACTION_EVENT, label: 'A button click' },
];

export const ACTION_ID_FIELD = 'action.id';
export const ACTION_VALUE_FIELD = 'action.value';

export const ACTION_ID_MATCH_OPTIONS = [
  { value: 'eq', label: 'is' },
  { value: 'starts_with', label: 'starts with' },
  { value: 'regex', label: 'matches regex' },
];

export const ACTION_VALUE_MATCH_OPTIONS = [
  { value: 'contains', label: 'contains' },
  { value: 'eq', label: 'is' },
];

export const CLICKABLE_BY_OPTIONS = [
  { value: 'project_members', label: 'Project members (linked Slack accounts)' },
  { value: 'anyone', label: 'Anyone in the channel' },
];

export interface ChatActionValue {
  actionIdOp: string;
  actionId: string;
  actionValueOp: string;
  actionValue: string;
  clickableBy: string;
  lockButtons: boolean;
}

export const isChatAction = (t: Pick<Trigger, 'event_type'>): boolean => t.event_type === CHAT_ACTION_EVENT;

// A condition stored as a bare value is an equality match.
export function actionCondition(
  predicate: Record<string, unknown>,
  field: string,
): { op: string; value: string } | null {
  const raw = predicate[field];
  if (raw === null || raw === undefined) return null;
  if (typeof raw === 'object' && !Array.isArray(raw)) {
    const { op, value } = raw as { op?: unknown; value?: unknown };
    return { op: typeof op === 'string' ? op : 'eq', value: value == null ? '' : String(value) };
  }
  return { op: 'eq', value: String(raw) };
}

export function chatActionValueFromTrigger(trigger: Trigger | null): ChatActionValue {
  const predicate = trigger && isChatAction(trigger) ? (trigger.filter_predicate ?? {}) : {};
  const id = actionCondition(predicate, ACTION_ID_FIELD);
  const value = actionCondition(predicate, ACTION_VALUE_FIELD);
  return {
    actionIdOp: id?.op ?? 'eq',
    actionId: id?.value ?? '',
    actionValueOp: value?.op ?? 'contains',
    actionValue: value?.value ?? '',
    clickableBy: trigger?.clickable_by ?? 'project_members',
    lockButtons: trigger?.lock_buttons ?? true,
  };
}

export function chatActionConditions(value: ChatActionValue): Record<string, unknown> {
  const id = value.actionId.trim();
  const conditions: Record<string, unknown> = {
    [ACTION_ID_FIELD]: value.actionIdOp === 'eq' ? id : { op: value.actionIdOp, value: id },
  };
  if (value.actionValue.trim()) {
    conditions[ACTION_VALUE_FIELD] = { op: value.actionValueOp, value: value.actionValue.trim() };
  }
  return conditions;
}
