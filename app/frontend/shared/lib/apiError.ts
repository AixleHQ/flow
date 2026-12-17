/**
 * The body of a refused JSON request: `code` for a script to branch on, `message` for a person,
 * `details` when the error carries data.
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
  const message = asRecord(body)?.message;
  return typeof message === 'string' && message ? message : null;
}

/** The stable word for the kind of refusal, or undefined when the body has none. */
export function errorCode(body: unknown): string | undefined {
  const code = asRecord(body)?.code;
  return typeof code === 'string' ? code : undefined;
}

/** The data the refusal carries, or undefined when it carries none. */
export function errorDetails(body: unknown): Record<string, unknown> | undefined {
  return asRecord(asRecord(body)?.details) ?? undefined;
}
