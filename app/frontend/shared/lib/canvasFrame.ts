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
