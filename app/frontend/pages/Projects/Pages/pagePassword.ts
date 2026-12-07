import { apiRequest } from 'shared/lib/apiFetch';
import { passwordCompanyProjectPagePath } from 'shared/routes';

export interface PagePassword {
  password: string;
  link: string;
}

export type PasswordChange = { op: 'regenerate' } | { op: 'set'; password: string };

export const MIN_PASSWORD_LENGTH = 12;

export function requestPagePassword(projectId: number, pageId: number, change?: PasswordChange) {
  return apiRequest<PagePassword>(passwordCompanyProjectPagePath(projectId, pageId), {
    method: 'POST',
    ...(change ? { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(change) } : {}),
  });
}
