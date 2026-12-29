import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import * as Sentry from '@sentry/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { act, renderPage, screen, userEvent } from 'test/renderPage';

import { describeChunkError, registerPreloadErrorReload } from './preloadErrorReload';
import { registerGuard } from './unsaved-changes/guards';

const RELOAD_AT_KEY = 'vitePreloadReloadedAt';

// Dispatch synchronously updates the global Mantine notifications store, which
// re-renders the mounted <Notifications>; wrap it in act() to keep React happy.
const dispatchPreloadError = (payload?: unknown) => {
  const event = Object.assign(new Event('vite:preloadError', { cancelable: true }), { payload });
  act(() => {
    window.dispatchEvent(event);
  });
  return event;
};

type VisitListener = (event: { detail: { visit: Record<string, unknown> } }) => void;

const startVisit = (method: string, path: string) => {
  const call = vi
    .mocked(router.on)
    .mock.calls.filter(([type]) => type === 'start')
    .at(-1);
  const listener = call?.[1] as unknown as VisitListener;
  listener({
    detail: { visit: { method, url: new URL(path, window.location.origin), prefetch: false, async: false } },
  });
};

// A real client whose beforeSend keeps each event and drops it. Client reports are off too,
// or the SDK would send one about the dropped events.
const captureSentryEvents = () => {
  const events: Sentry.Event[] = [];
  Sentry.init({
    dsn: 'https://public@o1.ingest.sentry.io/1',
    defaultIntegrations: false,
    sendClientReports: false,
    beforeSend: (event) => {
      events.push(event);
      return null;
    },
  });
  return events;
};

const CSS_ERROR = new Error('Unable to preload CSS for https://cdn.example.com/x/NewPage-abc.css');
const JS_ERROR = new TypeError('Failed to fetch dynamically imported module: https://cdn.example.com/x/Foo.js');

describe('describeChunkError', () => {
  it('recognises a stylesheet that failed to preload and takes its URL', () => {
    expect(describeChunkError(CSS_ERROR)).toEqual({
      kind: 'css',
      url: 'https://cdn.example.com/x/NewPage-abc.css',
      message: CSS_ERROR.message,
    });
  });

  it('recognises a module that failed to import and takes its URL', () => {
    expect(describeChunkError(JS_ERROR)).toEqual({
      kind: 'js',
      url: 'https://cdn.example.com/x/Foo.js',
      message: JS_ERROR.message,
    });
  });

  it('reads a payload that is not an Error as text', () => {
    expect(describeChunkError('Unable to preload CSS for /assets/a.css')).toEqual({
      kind: 'css',
      url: '/assets/a.css',
      message: 'Unable to preload CSS for /assets/a.css',
    });
  });

  it('treats an unknown message as a script failure without a URL', () => {
    expect(describeChunkError(new Error('Something else'))).toEqual({
      kind: 'js',
      url: null,
      message: 'Something else',
    });
    expect(describeChunkError(undefined)).toEqual({ kind: 'js', url: null, message: 'undefined' });
  });
});

describe('registerPreloadErrorReload', () => {
  let unregister: () => void;
  let reloadSpy: ReturnType<typeof vi.fn>;
  let assignSpy: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    // Notifications live in a global Mantine store; a persistent (autoClose:false)
    // notice from one test would otherwise leak into the next.
    notifications.clean();
    window.sessionStorage.clear();
    reloadSpy = vi.fn();
    assignSpy = vi.fn();
    // jsdom's location.reload is non-configurable via spyOn on some versions;
    // redefine it directly so we can assert it was called.
    Object.defineProperty(window, 'location', {
      configurable: true,
      value: { ...window.location, reload: reloadSpy, assign: assignSpy },
    });
  });

  afterEach(async () => {
    unregister?.();
    vi.useRealTimers();
    vi.restoreAllMocks();
    await Sentry.getClient()?.close();
  });

  it('reloads into the new version and records a guard timestamp', () => {
    unregister = registerPreloadErrorReload();

    const event = dispatchPreloadError();

    expect(event.defaultPrevented).toBe(true);
    expect(reloadSpy).toHaveBeenCalledTimes(1);
    expect(Number(window.sessionStorage.getItem(RELOAD_AT_KEY))).toBeGreaterThan(0);
  });

  it('reloads once and reports nothing when the stylesheet and the script fail before the reload', async () => {
    const events = captureSentryEvents();
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(CSS_ERROR);
    const second = dispatchPreloadError(JS_ERROR);
    await Sentry.flush(2000);

    expect(second.defaultPrevented).toBe(true);
    expect(reloadSpy).toHaveBeenCalledTimes(1);
    expect(screen.queryByText('Part of the page failed to load')).not.toBeInTheDocument();
    expect(events).toHaveLength(0);
  });

  it('handles a failure again when the automatic reload never replaced the page', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    unregister = registerPreloadErrorReload();
    renderPage(<div />);
    startVisit('get', '/company/projects/7/board');
    dispatchPreloadError(JS_ERROR);

    await act(() => vi.advanceTimersByTimeAsync(5_000));
    dispatchPreloadError(JS_ERROR);

    expect(await screen.findByText('Part of the page failed to load')).toBeInTheDocument();
  });

  it('goes on to the page being visited when the chunk belonged to that visit', () => {
    unregister = registerPreloadErrorReload();

    startVisit('get', '/company/projects/7/board');
    dispatchPreloadError();

    expect(assignSpy).toHaveBeenCalledWith(`${window.location.origin}/company/projects/7/board`);
    expect(reloadSpy).not.toHaveBeenCalled();
  });

  it('reloads in place when the chunk belonged to a form submission', () => {
    unregister = registerPreloadErrorReload();

    startVisit('post', '/login/identify');
    dispatchPreloadError();

    expect(reloadSpy).toHaveBeenCalledTimes(1);
    expect(assignSpy).not.toHaveBeenCalled();
  });

  it('asks first when a form holds unsaved changes', async () => {
    unregister = registerPreloadErrorReload();
    const removeGuard = registerGuard({ dirty: true });

    renderPage(<div />);
    dispatchPreloadError();

    expect(await screen.findByText('New version available')).toBeInTheDocument();
    expect(reloadSpy).not.toHaveBeenCalled();

    await userEvent.click(screen.getByRole('button', { name: 'Reload' }));
    expect(reloadSpy).toHaveBeenCalledTimes(1);
    removeGuard();
  });

  it('stops reloading if a chunk still fails right after a reload (loop guard)', async () => {
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError();

    expect(await screen.findByText('Part of the page failed to load')).toBeInTheDocument();
    expect(reloadSpy).not.toHaveBeenCalled();
    expect(assignSpy).not.toHaveBeenCalled();
  });

  it('offers a reload when a stylesheet still fails after a reload, and reports it once', async () => {
    const events = captureSentryEvents();
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(CSS_ERROR);
    dispatchPreloadError(CSS_ERROR);
    await Sentry.flush(2000);

    expect(await screen.findByText('Part of the page failed to load')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Reload' })).toBeInTheDocument();
    expect(reloadSpy).not.toHaveBeenCalled();
    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({
      message: 'A page chunk still failed to load after a reload',
      level: 'warning',
      tags: { chunk_kind: 'css' },
      extra: { error: CSS_ERROR.message, chunk_url: 'https://cdn.example.com/x/NewPage-abc.css' },
    });
  });

  it('reports a script that still fails after a reload as a script', async () => {
    const events = captureSentryEvents();
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(JS_ERROR);
    await Sentry.flush(2000);

    expect(await screen.findByText('Part of the page failed to load')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Reload' })).toBeInTheDocument();
    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({
      tags: { chunk_kind: 'js' },
      extra: { chunk_url: 'https://cdn.example.com/x/Foo.js' },
    });
  });

  it('shows one notice and reports both when the stylesheet and the script of a page fail', async () => {
    const events = captureSentryEvents();
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(CSS_ERROR);
    dispatchPreloadError(JS_ERROR);
    await Sentry.flush(2000);

    expect(await screen.findAllByText('Part of the page failed to load')).toHaveLength(1);
    expect(events.map((event) => event.tags?.chunk_kind)).toEqual(['css', 'js']);
  });

  it('keeps the stuck notice open until the user closes it', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(CSS_ERROR);
    expect(await screen.findByText('Part of the page failed to load')).toBeInTheDocument();

    await act(() => vi.advanceTimersByTimeAsync(30_000));

    expect(screen.getByText('Part of the page failed to load')).toBeInTheDocument();
  });

  it('reloads from the stuck notice only when the user asks, renewing the loop guard', async () => {
    const earlierReloadAt = Date.now() - 5_000;
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(earlierReloadAt));
    unregister = registerPreloadErrorReload();

    renderPage(<div />);
    dispatchPreloadError(CSS_ERROR);
    expect(reloadSpy).not.toHaveBeenCalled();

    await userEvent.click(await screen.findByRole('button', { name: 'Reload' }));

    expect(reloadSpy).toHaveBeenCalledTimes(1);
    expect(Number(window.sessionStorage.getItem(RELOAD_AT_KEY))).toBeGreaterThan(earlierReloadAt);
  });

  it('reloads again for a new deploy once the stale guard flag has aged out', () => {
    // A guard flag older than the window belongs to an earlier, resolved reload.
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now() - 60_000));
    unregister = registerPreloadErrorReload();

    // Registration clears the aged-out flag so the next deploy is handled fresh.
    expect(window.sessionStorage.getItem(RELOAD_AT_KEY)).toBeNull();

    dispatchPreloadError();

    expect(reloadSpy).toHaveBeenCalledTimes(1);
  });

  it('is idempotent: a second registration does not handle the error twice', () => {
    unregister = registerPreloadErrorReload();
    const secondCleanup = registerPreloadErrorReload();

    dispatchPreloadError();

    expect(reloadSpy).toHaveBeenCalledTimes(1);
    secondCleanup();
  });
});
