import { renderHook, waitFor } from '@testing-library/react';
import { afterEach, describe, expect, it } from 'vitest';

import { inboxCountLabel, useInboxTitle } from './useInbox';

afterEach(() => {
  document.title = '';
});

describe('useInboxTitle', () => {
  it('puts the unread count in front of the title and takes it off again', () => {
    document.title = 'Board · Aixle Flow';
    const { rerender, unmount } = renderHook(({ count }) => useInboxTitle(count), { initialProps: { count: 3 } });
    expect(document.title).toBe('(3) Board · Aixle Flow');

    rerender({ count: 0 });
    expect(document.title).toBe('Board · Aixle Flow');

    rerender({ count: 150 });
    expect(document.title).toBe('(99+) Board · Aixle Flow');
    unmount();
    expect(document.title).toBe('Board · Aixle Flow');
  });

  it('prefixes a title a page sets later, even when the title element is replaced', async () => {
    const { unmount } = renderHook(() => useInboxTitle(4));

    const title = document.createElement('title');
    title.textContent = 'Inbox';
    document.head.replaceChildren(title);

    await waitFor(() => expect(document.title).toBe('(4) Inbox'));
    unmount();
  });
});

describe('inboxCountLabel', () => {
  it('caps at 99+', () => {
    expect(inboxCountLabel(7)).toBe('7');
    expect(inboxCountLabel(100)).toBe('99+');
  });
});
