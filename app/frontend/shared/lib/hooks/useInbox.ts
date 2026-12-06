import { usePage } from '@inertiajs/react';
import { useEffect } from 'react';

import type { SharedProps } from 'shared/ui/types';

import { useInertiaCableStream } from './useInertiaCableStream';

/** What the sidebar and the tab title show; "99+" past the server's cap. */
export function inboxCountLabel(count: number): string {
  return count > 99 ? '99+' : String(count);
}

/** The signed-in person's unread Inbox count, as the last page load or refresh sent it. */
export function useInboxCount(): number {
  return usePage<SharedProps>().props.inbox?.unreadCount ?? 0;
}

/**
 * Keeps the count live: reloads it whenever the person's Inbox changes. Mounted once, by the
 * layout; everything else reads the count with useInboxCount.
 */
export function useInboxStream() {
  const { inbox } = usePage<SharedProps>().props;
  useInertiaCableStream(inbox?.stream, { only: ['inbox'], debounceMs: 300 });
}

const PREFIX = /^\(\d+\+?\) /;

/**
 * Puts the unread count in front of the browser tab's title, "(3) Board · Aixle Flow". Pages set
 * the title themselves with <Head>, after this runs, and Inertia's head manager replaces the
 * <title> element rather than editing it, so the whole <head> is watched.
 */
export function useInboxTitle(count: number) {
  useEffect(() => {
    const apply = () => {
      const base = document.title.replace(PREFIX, '');
      const next = count > 0 ? `(${inboxCountLabel(count)}) ${base}` : base;
      if (document.title !== next) document.title = next;
    };
    apply();
    const observer = new MutationObserver(apply);
    observer.observe(document.head, { childList: true, characterData: true, subtree: true });
    return () => {
      observer.disconnect();
      document.title = document.title.replace(PREFIX, '');
    };
  }, [count]);
}
