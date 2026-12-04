import { router } from '@inertiajs/react';
import { Text } from '@mantine/core';
import { modals } from '@mantine/modals';

import {
  companyProjectCloudAccessGoogleRolePath,
  companyProjectCloudAccessGoogleRolesPath,
  verifyCompanyProjectCloudAccessGoogleRolePath,
} from 'shared/routes';

import { requestJson } from './requestJson';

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
    ? router.post(companyProjectCloudAccessGoogleRolesPath(projectId), roleBody(role), options)
    : router.patch(companyProjectCloudAccessGoogleRolePath(projectId, roleId), roleBody(role), options);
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
    onConfirm: () =>
      router.delete(companyProjectCloudAccessGoogleRolePath(projectId, role.id), { preserveScroll: true }),
  });

export const verifyGoogleRole = (projectId: number, roleId: number) =>
  requestJson(
    verifyCompanyProjectCloudAccessGoogleRolePath(projectId, roleId),
    { method: 'POST' },
    'Flow could not verify the role',
  ) as Promise<GoogleVerifyResult>;
