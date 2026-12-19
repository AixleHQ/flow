import { apiFetch } from 'shared/lib/apiFetch';
import { latestCompanyProjectWorkflowRunsPath, profilePath, statusCompanyProjectWorkflowRunPath } from 'shared/routes';

export interface RunStatus {
  id?: number;
  state: string;
  finished: boolean;
  /** Set while a step waits for its agent's login to be renewed. */
  auth_pause?: { agent_type: string } | null;
}

/** Where the member renews the login a paused run waits for. */
export const signInAgainPath = (agentType: string) => profilePath({ authenticate: agentType });

async function fetchJson<T>(url: string): Promise<T | null> {
  try {
    const response = await apiFetch(url);
    return response.ok ? ((await response.json()) as T | null) : null;
  } catch {
    return null;
  }
}

export const fetchRunStatus = (projectId: number, runId: number) =>
  fetchJson<RunStatus>(statusCompanyProjectWorkflowRunPath(projectId, runId));

/** The newest run of a board card; null until a trigger has created one. */
export const fetchLatestRun = (projectId: number, taskId: number) =>
  fetchJson<RunStatus>(latestCompanyProjectWorkflowRunsPath(projectId, { task_id: taskId }));
