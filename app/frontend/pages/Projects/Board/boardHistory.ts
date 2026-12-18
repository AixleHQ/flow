// The boards this tab has left, most recent last, per project: deleting the open board goes back
// to the one opened before it.
const storageKey = (projectId: number) => `board-history:${projectId}`;

function read(projectId: number): string[] {
  try {
    const keys: unknown = JSON.parse(window.sessionStorage.getItem(storageKey(projectId)) ?? '[]');
    return Array.isArray(keys) ? keys.filter((key): key is string => typeof key === 'string') : [];
  } catch {
    return [];
  }
}

export function rememberBoardLeft(projectId: number, key: string) {
  const keys = [...read(projectId).filter((k) => k !== key), key].slice(-20);
  try {
    window.sessionStorage.setItem(storageKey(projectId), JSON.stringify(keys));
  } catch {
    // Storage is full or off: deleting a board then opens the first board instead.
  }
}

/** The board left most recently that is still among `remaining`. */
export function previousBoardKey(projectId: number, remaining: string[]): string | null {
  return (
    read(projectId)
      .reverse()
      .find((key) => remaining.includes(key)) ?? null
  );
}
