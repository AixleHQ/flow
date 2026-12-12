/**
 * The canvas URL when it is safe to frame with `allow-scripts allow-same-origin`: only on the
 * page's own canvas origin, and never on the app's origin, where that sandbox would hand the
 * framed content the app's cookies and DOM (docs/design/interactive-pages.md §6.9).
 */
export function frameableCanvasUrl(url: string | null | undefined, canvasOrigin: string): string | null {
  if (!url) return null;
  try {
    const { origin } = new URL(url);
    if (origin !== canvasOrigin || origin === window.location.origin) return null;
    return url;
  } catch {
    return null;
  }
}

/**
 * The query and fragment of the address the person opened, for the canvas: a link can open a
 * canvas on a view of its own (`?from=…&to=…`), as on the pages domain. `v` picks the version on
 * Flow's page screen and is not passed on.
 */
export function canvasLinkSuffix({ search, hash }: Pick<Location, 'search' | 'hash'>): string {
  const query = search
    .replace(/^\?/, '')
    .split('&')
    .filter((pair) => pair !== '' && pair.split('=')[0] !== 'v')
    .join('&');
  return (query ? `?${query}` : '') + hash;
}
