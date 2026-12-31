import * as Sentry from '@sentry/react';

import { carriesSecret, scrubQuery, scrubUrl } from 'shared/lib/urlScrub';
import type { SharedSettings } from 'shared/ui/types';

import { chunkLoadFailed } from './preloadErrorReload';

const escapeRegExp = (value: string): string => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const PII_NAME_FRAGMENTS = ['forwarded', '-ip', 'remote-', 'via', '-user'];

export { scrubUrl };

type StreamedSpan = Parameters<NonNullable<Sentry.BrowserOptions['beforeSendSpan']>>[0];

// `url.query` holds a bare query string, which scrubUrl would read as a path.
const scrubUrlAttribute = (key: string, value: string): string =>
  key === 'url.query' ? scrubQuery(value) : scrubUrl(value);

const isStringAttribute = (attribute: unknown): attribute is { value: string } =>
  typeof attribute === 'object' && attribute !== null && typeof (attribute as { value?: unknown }).value === 'string';

const scrubSpan = (span: StreamedSpan): StreamedSpan => {
  span.name = scrubUrl(span.name);
  Object.entries(span.attributes).forEach(([key, attribute]) => {
    if (!key.startsWith('url.') && key !== 'sentry.segment.name') return;
    if (typeof attribute === 'string') {
      span.attributes[key] = scrubUrlAttribute(key, attribute);
    } else if (isStringAttribute(attribute)) {
      attribute.value = scrubUrlAttribute(key, attribute.value);
    }
  });
  return span;
};

const scrubEvent = <T extends Sentry.Event>(event: T): T => {
  if (event.request?.url) event.request.url = scrubUrl(event.request.url);
  if (typeof event.transaction === 'string') event.transaction = scrubUrl(event.transaction);
  event.breadcrumbs?.forEach((crumb) => {
    const data = crumb.data as Record<string, unknown> | undefined;
    if (!data) return;
    ['url', 'from', 'to'].forEach((key) => {
      if (typeof data[key] === 'string') data[key] = scrubUrl(data[key] as string);
    });
  });
  return event;
};

const FRAME_URL_KEYS = ['url', 'from', 'to', 'previous'];

export const scrubRecordingEvent = (event: Sentry.ReplayFrameEvent): Sentry.ReplayFrameEvent => {
  if (event.data.tag !== 'breadcrumb' && event.data.tag !== 'performanceSpan') return event;
  const frame = event.data.payload as { op?: string; description?: string; data?: Record<string, unknown> };
  if (typeof frame.description === 'string' && /^(navigation|resource)\./.test(frame.op ?? '')) {
    frame.description = scrubUrl(frame.description);
  }
  const data = frame.data;
  if (data) {
    FRAME_URL_KEYS.forEach((key) => {
      if (typeof data[key] === 'string') data[key] = scrubUrl(data[key] as string);
    });
  }
  return event;
};

type ReplayEventFields = Sentry.Event & { urls?: unknown; segment_names?: unknown };

const scrubUrlList = (list: unknown): unknown =>
  Array.isArray(list) ? list.map((item) => (typeof item === 'string' ? scrubUrl(item) : item)) : list;

export const scrubReplayEvent = <T extends ReplayEventFields>(event: T): T => {
  if (event.type !== 'replay_event') return event;
  scrubEvent(event);
  event.urls = scrubUrlList(event.urls);
  event.segment_names = scrubUrlList(event.segment_names);
  return event;
};

type SentryIntegration = Extract<NonNullable<Sentry.BrowserOptions['integrations']>, unknown[]>[number];

const replayUrlScrubbing = (): SentryIntegration => ({
  name: 'ReplayUrlScrubbing',
  processEvent: (event) => scrubReplayEvent(event),
});

const isPageNotFound = (event: Sentry.ErrorEvent): boolean =>
  event.exception?.values?.some((exception) => exception.value?.startsWith('Page not found: ')) ?? false;

/**
 * Stops the replay when the person moves into a company with analytics off.
 * One turned back on starts recording again at the next full page load.
 */
export const syncSentryReplay = (settings: SharedSettings | undefined): void => {
  if (settings?.sentryReplay === false) void Sentry.getReplay()?.stop();
};

export const initSentry = (settings: SharedSettings): void => {
  const { env, appVersion, domain, sentryFrontendDsn, sentryTracesSampleRate } = settings;
  // A browser Sentry DSN is public by design (write-only ingest for one project),
  // so it rides in shared props — runtime-configurable via ENV, no rebuild needed.
  const dsn = sentryFrontendDsn ?? undefined;

  if (!dsn || env === 'development') return;
  // Somebody's tool showing our HTML in a frame of its own (srcdoc): the app cannot
  // run at that address, and its errors say nothing about ours.
  if (window.location.protocol === 'about:') return;

  Sentry.init({
    dsn,
    release: appVersion ?? undefined,
    environment: env,
    integrations: [
      Sentry.browserTracingIntegration(),
      // A replay records what the page shows — a personal MCP token displayed
      // once, config values, agent output — so text and inputs are masked, and
      // the agent's terminal and IDE frames are never recorded. The recording's
      // own first frame holds the raw page URL and no hook reaches it, so a page
      // opened on a token link is not recorded at all. Neither is anyone in a
      // company with analytics turned off (Analytics.enabled_for?).
      ...(carriesSecret(window.location.href) || settings.sentryReplay === false
        ? []
        : [
            Sentry.replayIntegration({
              maskAllText: true,
              maskAllInputs: true,
              blockAllMedia: true,
              block: ['iframe'],
              beforeAddRecordingEvent: scrubRecordingEvent,
            }),
            replayUrlScrubbing(),
          ]),
    ],
    tracesSampleRate: sentryTracesSampleRate ?? 1.0,
    tracePropagationTargets: [/^\//, new RegExp(`^https?://${escapeRegExp(domain)}(?=[/:?#]|$)`)],
    replaysSessionSampleRate: 0.1,
    replaysOnErrorSampleRate: 1.0,
    // Unset, Sentry 11 collects user info, cookies, headers and bodies. This is the
    // `sendDefaultPii: false` baseline of Sentry 10, as its migration guide spells it out.
    dataCollection: {
      userInfo: false,
      cookies: false,
      httpHeaders: { request: { deny: PII_NAME_FRAGMENTS }, response: { deny: PII_NAME_FRAGMENTS } },
      httpBodies: [],
      urlQueryParams: { deny: PII_NAME_FRAGMENTS },
      genAI: { inputs: false, outputs: false },
      databaseQueryData: false,
      queues: false,
      graphQL: { document: false, variables: false },
    },
    // A chunk that failed to load makes the page resolver report the page as missing;
    // the chunk failure itself is handled (and reported when it persists) on its own.
    beforeSend: (event) => (chunkLoadFailed() && isPageNotFound(event) ? null : scrubEvent(event)),
    beforeSendSpan: scrubSpan,
  });
};
