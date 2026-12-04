import type { AzureRolePicker } from '@/types/generated';

import type {
  AzureActivity,
  AzureConnection,
  AzureRole,
  AzureVerifyResult,
} from 'shared/resources/integrations/azureActions';

export const AZURE_TENANT = '0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c';
export const AZURE_CLIENT = '6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f';

export const buildAzureRole = (overrides: Partial<AzureRole> = {}): AzureRole => ({
  id: 1,
  name: 'ops',
  kind: 'app_registration',
  tenantId: AZURE_TENANT,
  clientId: AZURE_CLIENT,
  subscriptionId: null,
  tokenLifetimeSeconds: 3600,
  allowDrafts: false,
  subject: 'azure-role:1',
  ...overrides,
});

export const buildAzureActivity = (overrides: Partial<AzureActivity> = {}): AzureActivity => ({
  id: 1,
  createdAt: '2026-12-05T10:00:00Z',
  roleName: 'ops',
  clientId: AZURE_CLIENT,
  resource: 'https://management.azure.com',
  userName: 'Ada',
  workflowName: 'Nightly cleanup',
  stepName: 'Remove stale disks',
  workflowRunId: 601,
  ...overrides,
});

export const buildAzureConnection = (overrides: Partial<AzureConnection> = {}): AzureConnection => ({
  id: 9,
  status: 'active',
  issuerUrl: 'https://flow.example.com/oidc/9fK2abc',
  audience: 'api://AzureADTokenExchange',
  roles: [buildAzureRole()],
  activity: [],
  ...overrides,
});

export const buildAzureVerifyResult = (overrides: Partial<AzureVerifyResult> = {}): AzureVerifyResult => ({
  ok: true,
  subscriptions: [{ id: '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d', name: 'Production' }],
  graph_permissions: ['Organization.Read.All'],
  role_assignments: [
    {
      role: 'Reader',
      scope: '/subscriptions/9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d',
      actions: ['*/read'],
      data_actions: [],
    },
  ],
  failure: null,
  message: null,
  subject: 'azure-role:1',
  ...overrides,
});

export const buildAzureRolePicker = (overrides: Partial<AzureRolePicker> = {}): AzureRolePicker => ({
  id: 1,
  name: 'ops',
  kind: 'app_registration',
  clientId: AZURE_CLIENT,
  tenantId: AZURE_TENANT,
  ...overrides,
});
