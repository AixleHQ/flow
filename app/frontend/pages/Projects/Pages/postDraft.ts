import { router } from '@inertiajs/react';

import type { CanvasNote } from 'shared/resources/reviews/canvasMessages';

export const notesParam = (notes: CanvasNote[]) =>
  notes.map(({ label, text, anchor }) => ({ label, text: text.trim(), anchor }));

/**
 * Posts what a member wrote and stays on the page. The server refuses with a redirect that carries
 * an alert (the review closed meanwhile, chat went off, the size cap), so `onSent` runs only when
 * there is none: on a refusal the draft stays.
 */
export function postDraft(
  url: string,
  data: NonNullable<Parameters<typeof router.post>[1]>,
  { onSent, onRefused, onFinish }: { onSent?: () => void; onRefused?: () => void; onFinish?: () => void } = {},
) {
  let sent = false;
  router.post(url, data, {
    preserveScroll: true,
    preserveState: true,
    onSuccess: (visit) => {
      const flash = (visit.props as { flash?: { alert?: unknown } }).flash;
      sent = typeof flash?.alert !== 'string';
      if (sent) onSent?.();
    },
    onFinish: () => {
      if (!sent) onRefused?.();
      onFinish?.();
    },
  });
}
