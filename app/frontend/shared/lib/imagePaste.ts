import { errorMessage } from 'shared/lib/apiError';

/** What an agent CLI can attach; the container's upload server takes nothing else. */
const PASTABLE_TYPES = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp']);

export function pastedImages(data: DataTransfer | null): File[] {
  if (!data) return [];
  return Array.from(data.files).filter((file) => PASTABLE_TYPES.has(file.type));
}

/** Stores the image in the session's container and returns where it landed there. */
export async function uploadImage(url: string, image: File): Promise<string> {
  const response = await fetch(url, {
    method: 'POST',
    body: image,
    headers: { 'Content-Type': image.type },
    credentials: 'include',
  });
  const body = (await response.json().catch(() => ({}))) as { path?: string };
  if (!response.ok || !body.path) {
    throw new Error(refusalText(body) ?? 'The image could not be uploaded to this session');
  }
  return body.path;
}

// A running session keeps the upload server of the agent image it started from, and
// images built before the code/message format put the refusal in `error`.
function refusalText(body: unknown): string | null {
  const legacy = (body as { error?: unknown } | null)?.error;
  return errorMessage(body) ?? (typeof legacy === 'string' && legacy ? legacy : null);
}
