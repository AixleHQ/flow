import { type Dispatch, type SetStateAction, useEffect, useState } from 'react';

/**
 * State kept in sessionStorage for the tab's life. The chat is mounted again whenever the
 * editor panel opens or closes or the console goes full screen; what the person was writing
 * outlives that.
 */
export function useTabState<T>(key: string, initial: T): [T, Dispatch<SetStateAction<T>>] {
  const [value, setValue] = useState<T>(() => {
    try {
      const stored = sessionStorage.getItem(key);
      return stored === null ? initial : (JSON.parse(stored) as T);
    } catch {
      return initial;
    }
  });

  useEffect(() => {
    try {
      if (value === initial) sessionStorage.removeItem(key);
      else sessionStorage.setItem(key, JSON.stringify(value));
    } catch {
      // Storage refused (private mode, quota): the state lives in memory only.
    }
  }, [key, value, initial]);

  return [value, setValue];
}
