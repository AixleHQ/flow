import { useCallback, useEffect, useState } from 'react';

import { apiRequest } from 'shared/lib/apiFetch';
import { apiV1ProjectMovesPath } from 'shared/routes';

import type { MovesData, MovesState } from './types';

export function useMoves(projectId: number, days: number) {
  const [state, setState] = useState<MovesState>({ status: 'loading', data: null });
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let current = true;
    setState({ status: 'loading', data: null });
    apiRequest<MovesData>(apiV1ProjectMovesPath(projectId, { days })).then(
      (data) => {
        if (current) setState({ status: 'ready', data });
      },
      () => {
        if (current) setState({ status: 'error', data: null });
      },
    );
    return () => {
      current = false;
    };
  }, [projectId, days, attempt]);

  const retry = useCallback(() => setAttempt((n) => n + 1), []);

  return { moves: state, retry };
}
