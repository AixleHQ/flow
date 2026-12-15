import inertia from '@inertiajs/vite';
import { sentryVitePlugin } from '@sentry/vite-plugin';
import reactSwc from '@vitejs/plugin-react-swc';
import { defineConfig } from 'vite';
import ViteRuby from 'vite-plugin-ruby';
import tsconfigPaths from 'vite-tsconfig-paths';

export default defineConfig(({ mode }) => {
  // Without a token there is nowhere to send the maps, and public/vite is served as is:
  // a map left there would publish the source next to the bundle.
  const uploadSourcemaps = mode === 'production' && Boolean(process.env.SENTRY_AUTH_TOKEN);

  return {
    build: {
      // `hidden` leaves out the sourceMappingURL comment; the Sentry plugin never writes the maps out.
      sourcemap: uploadSourcemaps ? 'hidden' : false,
    },
    // The plugin crawls the whole checkout for tsconfig files, and .docker-cache
    // holds the dev stack's installed gems, some of which ship one.
    plugins: [
      ViteRuby(),
      tsconfigPaths({ skip: (dir) => dir === '.docker-cache' }),
      reactSwc(),
      inertia(),
      uploadSourcemaps &&
        sentryVitePlugin({
          authToken: process.env.SENTRY_AUTH_TOKEN,
          org: process.env.SENTRY_ORG,
          project: process.env.SENTRY_PROJECT,
          telemetry: false,
          // The plugin only logs a failed upload by default, and the release would ship
          // unreadable stack traces with a green build.
          errorHandler: (error) => {
            throw error;
          },
          release: {
            name: process.env.APP_VERSION || undefined,
            // The image build context has no .git (.dockerignore).
            setCommits: false,
          },
          sourcemaps: { delete: true },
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
