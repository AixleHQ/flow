import inertia from '@inertiajs/vite';
import { sentryVitePlugin } from '@sentry/vite-plugin';
import reactSwc from '@vitejs/plugin-react-swc';
import { defineConfig, loadEnv } from 'vite';
import ViteRuby from 'vite-plugin-ruby';
import tsconfigPaths from 'vite-tsconfig-paths';

export default defineConfig(({ mode }) => {
  // Source maps are built only to upload them to Sentry, which needs SENTRY_AUTH_TOKEN,
  // SENTRY_ORG and SENTRY_PROJECT (an image build given the build secret); they are never
  // written to the output. The setting must stay explicit: vite-plugin-ruby turns visible
  // source maps on for every production build.
  const uploadSourceMaps = Boolean(loadEnv(mode, '.', 'SENTRY_').SENTRY_AUTH_TOKEN);

  return {
    build: {
      sourcemap: uploadSourceMaps ? 'hidden' : false,
    },
    plugins: [
      ViteRuby(),
      // The plugin crawls the whole checkout for tsconfig files, and .docker-cache
      // holds the dev stack's installed gems, some of which ship one.
      tsconfigPaths({ skip: (dir) => dir === '.docker-cache' }),
      reactSwc(),
      inertia(),
      uploadSourceMaps &&
        sentryVitePlugin({
          telemetry: false,
          // The release comes from appVersion at runtime; injecting it would rename every chunk
          // on every release.
          release: { create: false, inject: false },
          sourcemaps: { delete: true },
          // A Sentry outage or a stale token must not stop a deploy.
          errorHandler: (error) => console.warn('Sentry source map upload failed:', error),
        }),
    ],
    resolve: {
      extensions: ['.js', '.jsx', '.ts', '.tsx'],
    },
    server: {
      allowedHosts: ['lvh.me', 'localhost', '127.0.0.1'],
    },
  };
});
