export interface TriggerCondition {
  field: string;
  op: string;
  value: string;
}

export const EMPTY_CONDITION: TriggerCondition = { field: '', op: 'eq', value: '' };

export function conditionFromPredicate(pred: Record<string, unknown>): TriggerCondition {
  const field = Object.keys(pred)[0];
  if (!field) return EMPTY_CONDITION;
  const raw = pred[field];
  if (raw && typeof raw === 'object') {
    const r = raw as { op?: string; value?: unknown };
    return { field, op: r.op ?? 'eq', value: r.value == null ? '' : String(r.value) };
  }
  return { field, op: 'eq', value: raw == null ? '' : String(raw) };
}

export function conditionPredicate({ field, op, value }: TriggerCondition): Record<string, unknown> {
  const key = field.trim();
  if (!key) return {};
  return { [key]: op === 'eq' ? value : { op, value } };
}
