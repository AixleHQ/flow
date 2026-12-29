import { createRoot } from 'react-dom/client';

import { chunkLoadStuck } from 'shared/lib/preloadErrorReload';

import { PageLoadFallback } from './AppCrashFallback';

/**
 * Inertia mounts nothing when the first page's chunk is missing, so the notice
 * from preloadErrorReload has nowhere to render. The error is always rethrown.
 */
export const handleBootFailure = (error: unknown): never => {
  const container = document.getElementById('app');
  if (container && chunkLoadStuck()) createRoot(container).render(<PageLoadFallback />);
  throw error;
};
