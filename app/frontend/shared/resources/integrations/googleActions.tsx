import { router } from '@inertiajs/react';
import { Text } from '@mantine/core';
import { modals } from '@mantine/modals';

import {
  companyProjectGoogleRolePath,
  companyProjectGoogleRolesPath,
  connectCompanyProjectGooglePath,
  disconnectCompanyProjectGooglePath,
  verifyCompanyProjectGoogleRolePath,
} from 'shared/routes';

import { issuerHostPath } from './awsOidcTrustPolicy';
import { requestJson } from './requestJson';

export const GOOGLE_NAME = 'Google Workspace & Cloud';

export const SCOPE_PREFIX = 'https://www.googleapis.com/auth/';

export const shortScope = (scope: string) => scope.replace(SCOPE_PREFIX, '');

export interface GoogleRole {
  id: number;
  name: string;
  kind: 'service_account';
  workloadIdentityProvider: string;
  serviceAccountEmail: string;
  scopes: string[];
  tokenLifetimeSeconds: number;
  accountEmail: string;
}

export interface GoogleActivity {
  id: number;
  createdAt: string;
  roleName: string;
  accountEmail: string;
  subject: string;
  userName: string | null;
  workflowName: string | null;
  stepName: string | null;
  workflowRunId: number | null;
}

export interface GoogleConnection {
  id: number;
  status: 'active' | 'inactive' | 'error';
  issuerUrl: string;
  attributeMapping: string;
  verifySubject: string;
  roles: GoogleRole[];
  workflows: { id: number; name: string }[];
  activity: GoogleActivity[];
}

export interface GoogleProps {
  canManage?: boolean;
  connection?: GoogleConnection | null;
}

/** The verify endpoint renders GoogleAccess::Verifier::Result as it is, so its keys stay snake_case. */
export interface GoogleVerifyResult {
  ok: boolean;
  account_email: string | null;
  scopes: string[];
  failure: string | null;
  message: string | null;
  subject: string;
  member: string;
}

export interface GoogleRoleInput {
  name: string;
  workloadIdentityProvider: string;
  serviceAccountEmail: string;
  scopes: string[];
  tokenLifetimeSeconds: number;
}

export const connectGoogle = (projectId: number, onConnected?: () => void) =>
  router.post(connectCompanyProjectGooglePath(projectId), {}, { preserveScroll: true, onSuccess: onConnected });

export const confirmGoogleDisconnect = (projectId: number) =>
  modals.openConfirmModal({
    title: `Disconnect ${GOOGLE_NAME}`,
    children: (
      <Text size="sm">
        Google refuses every token from this project until you reconnect, so steps that use these roles fail. The roles
        stay here, and the pool, provider and bindings stay in Google Cloud.
      </Text>
    ),
    labels: { confirm: 'Disconnect', cancel: 'Cancel' },
    confirmProps: { color: 'red' },
    onConfirm: () => router.delete(disconnectCompanyProjectGooglePath(projectId), { preserveScroll: true }),
  });

const roleCount = (count: number) => `${count} ${count === 1 ? 'role' : 'roles'}`;

export const googleSummary = (connection: GoogleConnection) =>
  connection.status === 'active'
    ? `${issuerHostPath(connection.issuerUrl)} · ${roleCount(connection.roles.length)}`
    : `Disconnected: Google refuses its tokens · ${roleCount(connection.roles.length)}`;

const roleBody = (role: GoogleRoleInput) => ({
  google_role: {
    name: role.name.trim(),
    workload_identity_provider: role.workloadIdentityProvider.trim(),
    service_account_email: role.serviceAccountEmail.trim(),
    scopes: role.scopes,
    token_lifetime_seconds: role.tokenLifetimeSeconds,
  },
});

export const saveGoogleRole = (
  projectId: number,
  roleId: number | null,
  role: GoogleRoleInput,
  callbacks: { onSuccess: () => void; onError: (errors: Record<string, string>) => void; onFinish?: () => void },
) => {
  const options = { preserveScroll: true, ...callbacks };
  return roleId == null
    ? router.post(companyProjectGoogleRolesPath(projectId), roleBody(role), options)
    : router.patch(companyProjectGoogleRolePath(projectId, roleId), roleBody(role), options);
};

export const confirmGoogleRoleDelete = (projectId: number, role: GoogleRole) =>
  modals.openConfirmModal({
    title: 'Delete role',
    children: (
      <Text size="sm">
        Delete <b>{role.name}</b>? Workflows and sessions that use it lose it. The service account in Google Cloud is
        not changed.
      </Text>
    ),
    labels: { confirm: 'Delete', cancel: 'Cancel' },
    confirmProps: { color: 'red' },
    onConfirm: () => router.delete(companyProjectGoogleRolePath(projectId, role.id), { preserveScroll: true }),
  });

export const verifyGoogleRole = (projectId: number, roleId: number) =>
  requestJson(
    verifyCompanyProjectGoogleRolePath(projectId, roleId),
    { method: 'POST' },
    'Flow could not verify the role',
  ) as Promise<GoogleVerifyResult>;
