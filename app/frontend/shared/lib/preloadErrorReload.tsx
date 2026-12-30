import { router } from '@inertiajs/react';
import { Button, Stack, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import * as Sentry from '@sentry/react';

import { hasUnsavedChanges } from 'shared/lib/unsaved-changes/guards';

// After a deploy, hashed Vite chunk filenames change, so an already-loaded SPA
// client that still holds the old index.html gets a 404 when it lazy-loads a
// route chunk. Vite emits a `vite:preloadError`
// event on `window` for exactly this failure. We reload into the new version —
// to the page the user was going to, when a visit was under way — or, with a
// form holding unsaved changes, ask first.

// sessionStorage key holding the epoch-ms of our last reload-for-new-version.
const RELOAD_AT_KEY = 'vitePreloadReloadedAt';

// If a chunk still fails within this window after we reloaded, the asset is
// genuinely gone (broken build, or a cache served the same stale index.html) —
// reloading again won't help, so we stop to avoid an endless reload loop.
const RELOAD_GUARD_MS = 10_000;

// Stable id so repeated errors update a single notification instead of stacking.
const NOTIFICATION_ID = 'vite-preload-error';

// Chunks the page works without, by the name Vite builds them under: posthog-js, which
// content blockers refuse. A reload would not bring it back, and would lose the page.
const OPTIONAL_CHUNK = /\/module\.full\.no-external-[^/]*\.js$/;

type ChunkKind = 'css' | 'js';
type ChunkError = { kind: ChunkKind; url: string | null; message: string };

let pendingVisitUrl: string | null = null;
let chunkFailed = false;
const reportedKinds = new Set<ChunkKind>();

const readReloadedAt = (): number => {
  try {
    return Number(window.sessionStorage.getItem(RELOAD_AT_KEY)) || 0;
  } catch {
    // sessionStorage can throw (private mode / disabled storage); treat as "never".
    return 0;
  }
};

export const reloadForNewVersion = (url?: string | null): void => {
  try {
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
  } catch {
    // Storage may be blocked — the reload itself still works, we just lose the
    // loop guard for this one reload.
  }
  if (url && url !== window.location.href) window.location.assign(url);
  else window.location.reload();
};

export const showNewVersionPrompt = (): void => {
  notifications.show({
    id: NOTIFICATION_ID,
    title: 'New version available',
    message: (
      <Stack gap="xs">
        <Text size="sm">A new version was just deployed. Reload to continue.</Text>
        <Button size="xs" variant="light" onClick={() => reloadForNewVersion()}>
          Reload
        </Button>
      </Stack>
    ),
    color: 'blue',
    autoClose: false,
    withCloseButton: true,
  });
};

const CSS_PRELOAD_PREFIX = 'Unable to preload CSS for ';
const JS_IMPORT_PREFIX = 'Failed to fetch dynamically imported module: ';

export const describeChunkError = (payload: unknown): ChunkError => {
  const message = payload instanceof Error ? payload.message : String(payload);
  // Vite's payload messages are not a public API: an unknown form falls back to the JS path.
  if (message.startsWith(CSS_PRELOAD_PREFIX)) {
    return { kind: 'css', url: message.slice(CSS_PRELOAD_PREFIX.length), message };
  }
  const url = message.startsWith(JS_IMPORT_PREFIX) ? message.slice(JS_IMPORT_PREFIX.length) : null;
  return { kind: 'js', url, message };
};

const showLoadFailedPrompt = (): void => {
  notifications.show({
    id: NOTIFICATION_ID,
    title: 'Part of the page failed to load',
    message: (
      <Stack gap="xs">
        <Text size="sm">Reload to try again.</Text>
        <Button size="xs" variant="light" onClick={() => reloadForNewVersion()}>
          Reload
        </Button>
      </Stack>
    ),
    color: 'red',
    autoClose: false,
    withCloseButton: true,
  });
};

const reportStuckChunk = ({ kind, url, message }: ChunkError): void => {
  if (reportedKinds.has(kind)) return;
  reportedKinds.add(kind);
  Sentry.captureMessage('A page chunk still failed to load after a reload', {
    level: 'warning',
    tags: { chunk_kind: kind },
    extra: { error: message, chunk_url: url },
  });
};

const handlePreloadError = (event: Event): void => {
  // Suppress Vite's default behavior of rethrowing the failure as an unhandled
  // rejection; we recover (or report) ourselves.
  event.preventDefault();
  const failure = describeChunkError((event as Event & { payload?: unknown }).payload);
  if (failure.url && OPTIONAL_CHUNK.test(failure.url)) return;
  chunkFailed = true;

  const reloadedAt = readReloadedAt();
  if (reloadedAt && Date.now() - reloadedAt < RELOAD_GUARD_MS) {
    showLoadFailedPrompt();
    reportStuckChunk(failure);
    return;
  }

  if (hasUnsavedChanges()) {
    showNewVersionPrompt();
    return;
  }

  reloadForNewVersion(pendingVisitUrl);
};

/**
 * Whether a chunk failed to load in this page's lifetime. The page resolver then
 * fails with "Page not found" for a component that does exist.
 */
export const chunkLoadFailed = (): boolean => chunkFailed;

let registered = false;

/**
 * Register the global `vite:preloadError` handler. Idempotent — calling it more
 * than once is a no-op. Returns a cleanup function that removes the listener.
 */
export const registerPreloadErrorReload = (): (() => void) => {
  if (registered) return () => {};
  registered = true;

  // A stale guard flag left over from an earlier (now-succeeded) reload must not
  // suppress the reload for a genuinely new deploy later in the session. Clear
  // it once it falls outside the guard window.
  const reloadedAt = readReloadedAt();
  if (reloadedAt && Date.now() - reloadedAt >= RELOAD_GUARD_MS) {
    try {
      window.sessionStorage.removeItem(RELOAD_AT_KEY);
    } catch {
      // ignore — a stale flag at worst suppresses one reload.
    }
  }

  const removeStart = router.on('start', (event) => {
    const { visit } = event.detail;
    if (visit.prefetch || visit.async) return;
    pendingVisitUrl = visit.method === 'get' ? visit.url.href : null;
  });
  const removeFinish = router.on('finish', (event) => {
    const { visit } = event.detail;
    if (!visit.prefetch && !visit.async) pendingVisitUrl = null;
  });

  window.addEventListener('vite:preloadError', handlePreloadError);
  return () => {
    window.removeEventListener('vite:preloadError', handlePreloadError);
    removeStart();
    removeFinish();
    pendingVisitUrl = null;
    chunkFailed = false;
    reportedKinds.clear();
    registered = false;
  };
};
