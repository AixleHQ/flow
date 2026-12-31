import { useEffect, useState } from 'react';

export type Fetched<T> = { status: 'loading' } | { status: 'failed' } | { status: 'ready'; data: T };

const LOADING = { status: 'loading' } as const;

/** What a URL answers, fetched once and kept while the page is open; null while there is nothing to ask for. */
export function useKeptJson<T>(url: string | null): Fetched<T> | null {
  const [results, setResults] = useState<Record<string, Fetched<T>>>({});
  const known = url ? results[url] : undefined;

  useEffect(() => {
    if (!url || known) return;
    const controller = new AbortController();
    fetch(url, { headers: { Accept: 'application/json' }, signal: controller.signal })
      .then((response) => {
        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        return response.json() as Promise<T>;
      })
      .then((data) => setResults((was) => ({ ...was, [url]: { status: 'ready', data } })))
      .catch(() => {
        if (!controller.signal.aborted) setResults((was) => ({ ...was, [url]: { status: 'failed' } }));
      });
    return () => controller.abort();
  }, [url, known]);

  if (!url) return null;
  return known ?? LOADING;
}
