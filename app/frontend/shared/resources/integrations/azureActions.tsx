import { router } from '@inertiajs/react';
import { Text } from '@mantine/core';
import { modals } from '@mantine/modals';

import {
  companyProjectCloudAccessAzureRolePath,
  companyProjectCloudAccessAzureRolesPath,
  verifyCompanyProjectCloudAccessAzureRolePath,
} from 'shared/routes';

import { requestJson } from './requestJson';

export type AzureRoleKind = 'app_registration' | 'managed_identity';

export const AZURE_ROLE_KINDS: { value: AzureRoleKind; label: string }[] = [
  { value: 'app_registration', label: 'App registration' },
  { value: 'managed_identity', label: 'Managed identity' },
];

export const azureKindLabel = (kind: AzureRoleKind) => AZURE_ROLE_KINDS.find((k) => k.value === kind)?.label ?? kind;

export interface AzureRole {
  id: number;
  name: string;
  kind: AzureRoleKind;
  tenantId: string;
  clientId: string;
  subscriptionId: string | null;
  tokenLifetimeSeconds: number;
  allowDrafts: boolean;
  subject: string;
}

export interface AzureActivity {
  id: number;
  createdAt: string;
  roleName: string;
  clientId: string;
  /** Null when the step was handed the signed assertion itself (`--env`), not an access token. */
  resource: string | null;
  userName: string | null;
  workflowName: string | null;
  stepName: string | null;
  workflowRunId: number | null;
}

export interface AzureConnection {
  id: number;
  status: 'active' | 'inactive' | 'error';
  issuerUrl: string;
  audience: string;
  roles: AzureRole[];
  activity: AzureActivity[];
}

export interface AzureRoleAssignment {
  role: string;
  scope: string;
  actions: string[];
  data_actions: string[];
}

/** The verify endpoint renders AzureAccess::Verifier::Result as it is, so its keys stay snake_case. */
export interface AzureVerifyResult {
  ok: boolean;
  subscriptions: { id: string; name: string }[];
  /** Null when Flow could not get a Graph token to read them. */
  graph_permissions?: string[] | null;
  /** Null when the identity may not read its own role assignments. */
  role_assignments?: AzureRoleAssignment[] | null;
  failure: string | null;
  message: string | null;
  subject: string;
}

export interface AzureRoleInput {
  name: string;
  kind: AzureRoleKind;
  tenantId: string;
  clientId: string;
  subscriptionId: string;
  tokenLifetimeSeconds: number;
  allowDrafts: boolean;
}

const roleBody = (role: AzureRoleInput) => ({
  azure_role: {
    name: role.name.trim(),
    kind: role.kind,
    tenant_id: role.tenantId.trim(),
    client_id: role.clientId.trim(),
    subscription_id: role.subscriptionId.trim(),
    token_lifetime_seconds: role.tokenLifetimeSeconds,
    allow_drafts: role.allowDrafts,
  },
});

export const saveAzureRole = (
  projectId: number,
  roleId: number | null,
  role: AzureRoleInput,
  callbacks: { onSuccess: () => void; onError: (errors: Record<string, string>) => void; onFinish?: () => void },
) => {
  const options = { preserveScroll: true, ...callbacks };
  return roleId == null
    ? router.post(companyProjectCloudAccessAzureRolesPath(projectId), roleBody(role), options)
    : router.patch(companyProjectCloudAccessAzureRolePath(projectId, roleId), roleBody(role), options);
};

export const confirmAzureRoleDelete = (projectId: number, role: AzureRole) =>
  modals.openConfirmModal({
    title: 'Delete role',
    children: (
      <Text size="sm">
        Delete <b>{role.name}</b>? Workflows and sessions that use it lose it. The identity and its federated credential
        in Azure are not changed.
      </Text>
    ),
    labels: { confirm: 'Delete', cancel: 'Cancel' },
    confirmProps: { color: 'red' },
    onConfirm: () =>
      router.delete(companyProjectCloudAccessAzureRolePath(projectId, role.id), { preserveScroll: true }),
  });

export const verifyAzureRole = (projectId: number, roleId: number) =>
  requestJson(
    verifyCompanyProjectCloudAccessAzureRolePath(projectId, roleId),
    { method: 'POST' },
    'Flow could not verify the role',
  ) as Promise<AzureVerifyResult>;

// docs/design/cloud-access-integration.md §4.1: Entra matches issuer, subject and audience exactly.
export const federatedCredentialCommand = (role: AzureRole, issuerUrl: string, audience: string) => {
  const name = `flow-${role.name}`;
  if (role.kind === 'managed_identity')
    return [
      'az identity federated-credential create \\',
      `  --name ${name} \\`,
      '  --identity-name <IDENTITY_NAME> \\',
      '  --resource-group <RESOURCE_GROUP> \\',
      `  --issuer ${issuerUrl} \\`,
      `  --subject ${role.subject} \\`,
      `  --audiences ${audience}`,
    ].join('\n');

  const parameters = JSON.stringify({ name, issuer: issuerUrl, subject: role.subject, audiences: [audience] });
  return [
    'az ad app federated-credential create \\',
    `  --id ${role.clientId} \\`,
    `  --parameters '${parameters}'`,
  ].join('\n');
};

export const roleAssignmentCommand = (role: AzureRole) =>
  [
    'az role assignment create \\',
    `  --assignee ${role.clientId} --role Reader \\`,
    `  --scope /subscriptions/${role.subscriptionId ?? '<SUBSCRIPTION_ID>'}`,
  ].join('\n');
