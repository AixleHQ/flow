import { router } from '@inertiajs/react';
import { type Subscription } from '@rails/actioncable';
import { useEffect, useRef } from 'react';

import { getConsumer } from '../actionCableConsumer';

interface Options {
  only?: string[];
  except?: string[];
  enabled?: boolean;
  debounceMs?: number;
  /** Reload no later than this after the first refresh of a burst, however long it keeps coming. */
  maxWaitMs?: number;
  /** Runs with each reload, for data the page holds outside its props. */
  onRefresh?: () => void;
}

/**
 * StrictMode-safe replacement for @inertia-cable/react's useInertiaCable.
 *
 * Defers subscribe via setTimeout(50) so React StrictMode's synchronous
 * mount→unmount→mount cancels the first attempt before it reaches
 * ActionCable, producing a single clean subscription on the second mount.
 *
 * Coalesces rapid broadcasts with a configurable debounce (default 150ms)
 * to avoid visual flickering from multiple near-simultaneous refreshes.
 */
export function useInertiaCableStream(signedStreamName: string | undefined, options: Options = {}) {
  const { only, except, enabled = true, debounceMs = 150, maxWaitMs, onRefresh } = options;

  const subRef = useRef<Subscription | null>(null);
  const optionsRef = useRef({ only, except, onRefresh });
  optionsRef.current = { only, except, onRefresh };
  const reloadTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const burstStartedAtRef = useRef<number | null>(null);

  useEffect(() => {
    if (!signedStreamName || !enabled) return;

    let cancelled = false;
    let connectedBefore = false;

    const scheduleReload = () => {
      if (reloadTimerRef.current) clearTimeout(reloadTimerRef.current);
      const now = Date.now();
      burstStartedAtRef.current ??= now;
      const delay =
        maxWaitMs === undefined
          ? debounceMs
          : Math.max(0, Math.min(debounceMs, burstStartedAtRef.current + maxWaitMs - now));
      reloadTimerRef.current = setTimeout(() => {
        reloadTimerRef.current = null;
        burstStartedAtRef.current = null;
        const opts = optionsRef.current;
        router.reload({
          ...(opts.only ? { only: opts.only } : {}),
          ...(opts.except ? { except: opts.except } : {}),
        });
        opts.onRefresh?.();
      }, delay);
    };

    const timer = setTimeout(() => {
      if (cancelled) return;

      const consumer = getConsumer();
      subRef.current = consumer.subscriptions.create(
        { channel: 'InertiaCable::StreamChannel', signed_stream_name: signedStreamName },
        {
          // A refresh broadcast while the socket was down never arrives, so a
          // reconnect reloads as if one had.
          connected() {
            if (connectedBefore) scheduleReload();
            connectedBefore = true;
          },
          rejected() {
            console.warn('[InertiaCableStream] rejected', { signedStreamName });
          },
          received(data: Record<string, unknown>) {
            if (data.type === 'refresh') scheduleReload();
          },
        },
      );
    }, 50);

    return () => {
      cancelled = true;
      clearTimeout(timer);
      if (reloadTimerRef.current) {
        clearTimeout(reloadTimerRef.current);
        reloadTimerRef.current = null;
      }
      burstStartedAtRef.current = null;
      if (subRef.current) {
        subRef.current.unsubscribe();
        subRef.current = null;
      }
    };
  }, [signedStreamName, enabled, debounceMs, maxWaitMs]);
}
