import { afterEach, describe, expect, it, type MockInstance, vi } from 'vitest';

import { buildSharedAnalytics } from 'test/factories/sharedProps';
import { jsonResponse } from 'test/fetchStub';

import type { SharedAnalytics } from 'shared/ui/types';

import { analytics, syncAnalytics } from './analytics';

// The real posthog-js, end to end: the server's `analytics.enabled` is the only
// switch, and with it off nothing leaves the browser.
const HOST = 'https://ph.example.test';

const pageWith = (analyticsProp: SharedAnalytics) => ({
  component: 'Projects/IndexPage',
  url: '/projects',
  props: { analytics: analyticsProp },
});

const posthogRequests = (spy: MockInstance<typeof fetch>) =>
  spy.mock.calls.map(([input]) => String(input)).filter((url) => url.startsWith(HOST));

describe('the analytics switch', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('loads nothing and sends nothing when the server says it is off', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ status: 1 }));

    syncAnalytics(pageWith({ ...buildSharedAnalytics({ host: HOST }), enabled: false }));
    analytics.track('project_opened');
    await new Promise((resolve) => setTimeout(resolve, 3_500));

    expect(analytics.anonymousId()).toBeNull();
    expect(posthogRequests(fetchSpy)).toEqual([]);
  });

  it('reports the page and its events to PostHog when the server says it is on', async () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResponse({ status: 1 }));

    syncAnalytics(pageWith(buildSharedAnalytics({ host: HOST })));
    analytics.track('project_opened');

    await vi.waitFor(() => expect(analytics.anonymousId()).toEqual(expect.any(String)), { timeout: 6_000 });
    await vi.waitFor(() => expect(posthogRequests(fetchSpy)).not.toEqual([]), { timeout: 6_000 });
  });
});
