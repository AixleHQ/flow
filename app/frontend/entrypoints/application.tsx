import { createInertiaApp, router } from '@inertiajs/react';
import { MantineProvider, localStorageColorSchemeManager } from '@mantine/core';
import { ModalsProvider } from '@mantine/modals';
import { Notifications } from '@mantine/notifications';
import * as Sentry from '@sentry/react';

import 'shared/lib/zodConfig';
import { installAnalytics, syncAnalytics } from 'shared/lib/analytics';
import { registerInertiaNetworkErrorNotice } from 'shared/lib/inertiaNetworkErrorNotice';
import { registerInertiaVersionGuard } from 'shared/lib/inertiaVersionGuard';
import { registerPreloadErrorReload } from 'shared/lib/preloadErrorReload';
import { ProductTourProvider, type TourPage } from 'shared/lib/productTour';
import { initSentry, syncSentryReplay } from 'shared/lib/sentry';
import { holdBrowserHistory } from 'shared/lib/unsaved-changes/guards';
import { cssVariablesResolver, mantineTheme } from 'shared/theme/mantineTheme';
import { InertiaRouteIndicator } from 'shared/ui';
import { AppCrashFallback, ProviderCrashFallback } from 'shared/ui/AppCrashFallback';
import { handleBootFailure } from 'shared/ui/bootFailure';
import type { SharedSettings } from 'shared/ui/types';

// Persist the chosen color scheme. Key matches the inline anti-flash script in
// app/views/layouts/inertia.html.haml so the scheme is applied before paint.
const colorSchemeManager = localStorageColorSchemeManager({ key: 'mantine-color-scheme-value' });

import '@mantine/core/styles.css';
import '@mantine/notifications/styles.css';
import '@mantine/dates/styles.css';
import './global.css';

// Initialize Sentry before the app mounts so boot-time errors are captured.
// With `use_script_element_for_initial_page`, Inertia serializes the initial
// page into a `<script type="application/json">` element (mirroring its own
// getInitialPageFromDOM) rather than the #app div's data-page attribute, so read
// it from there. Fall back to the div for the legacy attribute mode.
let bootVersion: string | null = null;
let bootPage: TourPage | null = null;
try {
  const pageJson =
    document.querySelector('script[data-page="app"][type="application/json"]')?.textContent ??
    document.getElementById('app')?.dataset.page;
  if (pageJson) {
    const page = JSON.parse(pageJson);
    bootVersion = typeof page.version === 'string' ? page.version : null;
    bootPage = typeof page.component === 'string' ? { component: page.component, props: page.props ?? {} } : null;
    if (page.props?.settings) {
      initSentry(page.props.settings);
    }
    // Before the first render, so what the first page sends as it mounts
    // already knows whether it may.
    if (page.component && page.props) syncAnalytics(page);
  }
} catch {
  // Sentry init will be skipped if page data is missing or malformed
}

// Recover from stale Vite chunk 404s after a deploy by reloading into the new version.
registerPreloadErrorReload();
registerInertiaVersionGuard(bootVersion);
registerInertiaNetworkErrorNotice();

// Must run before createInertiaApp: the unsaved-changes hold on browser Back/Forward has to sit
// ahead of Inertia's own popstate listener, and listeners run in the order they were added.
holdBrowserHistory();

// Product analytics follows Inertia's navigation; registered before the app
// mounts, so the initial page's navigate event is heard as well.
installAnalytics(router);
router.on('navigate', (event) => syncSentryReplay(event.detail.page.props.settings as SharedSettings | undefined));

createInertiaApp({
  strictMode: true,

  pages: {
    path: '../pages',
    extension: '.tsx',
    lazy: true,
  },

  withApp(app: React.ReactNode) {
    return (
      <Sentry.ErrorBoundary fallback={<ProviderCrashFallback />}>
        <MantineProvider
          theme={mantineTheme}
          defaultColorScheme="dark"
          colorSchemeManager={colorSchemeManager}
          cssVariablesResolver={cssVariablesResolver}
        >
          <ModalsProvider>
            <Notifications position="top-right" />
            <InertiaRouteIndicator />
            <ProductTourProvider initialPage={bootPage}>
              <Sentry.ErrorBoundary fallback={({ resetError }) => <AppCrashFallback resetError={resetError} />}>
                {app}
              </Sentry.ErrorBoundary>
            </ProductTourProvider>
          </ModalsProvider>
        </MantineProvider>
      </Sentry.ErrorBoundary>
    );
  },
}).catch(handleBootFailure);
