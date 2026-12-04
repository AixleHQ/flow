import type { GoogleRolePicker } from '@/types/generated';

import type {
  GoogleActivity,
  GoogleConnection,
  GoogleProps,
  GoogleRole,
  GoogleVerifyResult,
} from 'shared/resources/integrations/googleActions';

export const GOOGLE_PROVIDER = 'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow';

export const buildGoogleRole = (overrides: Partial<GoogleRole> = {}): GoogleRole => ({
  id: 1,
  name: 'reports',
  kind: 'service_account',
  workloadIdentityProvider: GOOGLE_PROVIDER,
  serviceAccountEmail: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  scopes: ['https://www.googleapis.com/auth/spreadsheets', 'https://www.googleapis.com/auth/drive.readonly'],
  tokenLifetimeSeconds: 3600,
  accountEmail: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  ...overrides,
});

export const buildGoogleActivity = (overrides: Partial<GoogleActivity> = {}): GoogleActivity => ({
  id: 1,
  createdAt: '2026-12-04T10:00:00Z',
  roleName: 'reports',
  accountEmail: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  subject: 'workflow:12:step:34',
  userName: 'Ada',
  workflowName: 'Weekly report',
  stepName: 'Fill the sheet',
  workflowRunId: 501,
  ...overrides,
});

export const buildGoogleConnection = (overrides: Partial<GoogleConnection> = {}): GoogleConnection => ({
  id: 9,
  status: 'active',
  issuerUrl: 'https://flow.example.com/oidc/9fK2abc',
  attributeMapping:
    'google.subject=assertion.sub,attribute.kind=assertion.flow_kind,attribute.workflow=assertion.flow_workflow',
  verifySubject: 'verify:integration:9',
  roles: [buildGoogleRole()],
  workflows: [
    { id: 12, name: 'Weekly report' },
    { id: 14, name: 'Nightly export' },
  ],
  activity: [],
  ...overrides,
});

export const buildGoogleProps = (overrides: Partial<GoogleProps> = {}): GoogleProps => ({
  canManage: true,
  connection: buildGoogleConnection(),
  ...overrides,
});

export const buildGoogleVerifyResult = (overrides: Partial<GoogleVerifyResult> = {}): GoogleVerifyResult => ({
  ok: true,
  account_email: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  scopes: ['https://www.googleapis.com/auth/spreadsheets', 'https://www.googleapis.com/auth/drive.readonly'],
  failure: null,
  message: null,
  subject: 'verify:integration:9',
  member:
    'principal://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7/subject/verify:integration:9',
  ...overrides,
});

export const buildGoogleRolePicker = (overrides: Partial<GoogleRolePicker> = {}): GoogleRolePicker => ({
  id: 1,
  name: 'reports',
  kind: 'service_account',
  accountEmail: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  scopes: ['https://www.googleapis.com/auth/spreadsheets'],
  ...overrides,
});
