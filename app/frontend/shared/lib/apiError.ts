/**
 * The body of a refused `/api/v1` request: `code` for a script to branch on, `message` for a
 * person, `details` when the error carries data. The older `error` and `errors` fields stay
 * in the body until a later breaking change removes them, so a body from an endpoint that has
 * not moved to the format yet still reads through `errorMessage`.
 */
export interface ApiErrorBody {
  code?: string;
  message?: string;
  details?: Record<string, unknown>;
}

function asRecord(body: unknown): Record<string, unknown> | null {
  return body && typeof body === 'object' && !Array.isArray(body) ? (body as Record<string, unknown>) : null;
}

/** The server's own words for a refusal, or null when its body has none. */
export function errorMessage(body: unknown): string | null {
  const fields = asRecord(body);
  if (!fields) return null;
  for (const candidate of [fields.message, fields.error]) {
    if (typeof candidate === 'string' && candidate) return candidate;
  }
  if (Array.isArray(fields.errors) && fields.errors.length > 0) return fields.errors.map(String).join(', ');
  return null;
}

/** The stable word for the kind of refusal, or undefined for an endpoint that has no code yet. */
export function errorCode(body: unknown): string | undefined {
  const code = asRecord(body)?.code;
  return typeof code === 'string' ? code : undefined;
}

/** The data the refusal carries, or undefined when it carries none. */
export function errorDetails(body: unknown): Record<string, unknown> | undefined {
  return asRecord(asRecord(body)?.details) ?? undefined;
}
