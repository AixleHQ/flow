import posthog from 'posthog-js/dist/module.full.no-external';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildSharedAnalytics } from 'test/factories/sharedProps';
import { jsonResponse } from 'test/fetchStub';

import { syncAnalytics } from './analytics';

// The real posthog-js. It records only once the project's remote config says
// replay is on, so that config has to load; then `record` alone decides. Its
// own file, because posthog-js loads the config once per page and keeps it.
const HOST = 'https://ph.example.test';

const pageWith = (record: boolean) => ({
  component: 'Projects/IndexPage',
  url: '/projects',
  props: { analytics: buildSharedAnalytics({ host: HOST, record }) },
});

describe('session recording', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('starts only where the server says to record, once the project has replay on', async () => {
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementation(async (input) =>
        String(input).startsWith(`${HOST}/array/phc_test/config`)
          ? jsonResponse({ sessionRecording: { endpoint: '/s/' } })
          : jsonResponse({ status: 1 }),
      );

    syncAnalytics(pageWith(false));
    await vi.waitFor(() =>
      expect(fetchSpy.mock.calls.map(([input]) => String(input))).toContainEqual(
        expect.stringContaining(`${HOST}/array/phc_test/config`),
      ),
    );
    expect(posthog.sessionRecordingStarted()).toBe(false);

    syncAnalytics(pageWith(true));
    await vi.waitFor(() => expect(posthog.sessionRecordingStarted()).toBe(true));
  });
});
