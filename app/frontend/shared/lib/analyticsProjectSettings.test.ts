import posthog from 'posthog-js/dist/module.full.no-external';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildSharedAnalytics } from 'test/factories/sharedProps';
import { jsonResponse } from 'test/fetchStub';

import { syncAnalytics } from './analytics';

// The real posthog-js, under a PostHog project whose settings say the opposite
// of analytics.ts. Its own file, because posthog-js loads them once per page.
const HOST = 'https://ph.example.test';

describe("the PostHog project's settings", () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('neither turn heatmaps off nor turn exception capture on', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) =>
      String(input).startsWith(`${HOST}/array/phc_test/config`)
        ? jsonResponse({ heatmaps: false, autocaptureExceptions: true })
        : jsonResponse({ status: 1 }),
    );

    syncAnalytics({
      component: 'Projects/IndexPage',
      url: '/projects',
      props: { analytics: buildSharedAnalytics({ host: HOST }) },
    });
    await vi.waitFor(() => {
      expect(posthog.get_property('$heatmaps_enabled_server_side')).toBe(false);
      expect(posthog.get_property('$exception_capture_enabled_server_side')).toBe(true);
    });

    expect(posthog.heatmaps?.isEnabled).toBe(true);
    expect(posthog.exceptionObserver?.isEnabled).toBe(false);
  });
});
