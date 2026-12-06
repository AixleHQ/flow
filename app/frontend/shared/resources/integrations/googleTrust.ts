// The Google Cloud setup a service account role needs (docs/design/google-integration.md §5.3):
// a pool and an OIDC provider that trust the integration's issuer, and bindings that let
// Flow's callers act as the service account.

export interface ProviderParts {
  projectNumber: string;
  poolId: string;
  providerId: string;
}

export interface GoogleSetupInput extends ProviderParts {
  issuerUrl: string;
  attributeMapping: string;
  serviceAccountEmail: string;
  verifySubject: string;
  displayName: string;
  /** Empty trusts every workflow of the project: the pool is the integration's own. */
  workflowIds: number[];
  allowDrafts: boolean;
}

const PROVIDER =
  /^(?:(?:https:)?\/\/iam\.googleapis\.com\/)?projects\/(\d+)\/locations\/global\/workloadIdentityPools\/([a-z0-9-]{4,32})\/providers\/([a-z0-9-]{4,32})$/;
const PROJECT_NUMBER = /^\d{6,20}$/;
const POOL_OR_PROVIDER_ID = /^[a-z0-9-]{4,32}$/;
const SERVICE_ACCOUNT = /^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com$/;

export const GOOGLE_APIS = ['iamcredentials.googleapis.com', 'sts.googleapis.com'];

export const isProjectNumber = (value: string) => PROJECT_NUMBER.test(value);
export const isPoolOrProviderId = (value: string) => POOL_OR_PROVIDER_ID.test(value);
export const isServiceAccountEmail = (value: string) => SERVICE_ACCOUNT.test(value.toLowerCase());

export function parseProvider(resource: string): ProviderParts | null {
  const match = PROVIDER.exec(resource.trim());
  return match ? { projectNumber: match[1], poolId: match[2], providerId: match[3] } : null;
}

export const providerResource = ({ projectNumber, poolId, providerId }: ProviderParts) =>
  `projects/${projectNumber}/locations/global/workloadIdentityPools/${poolId}/providers/${providerId}`;

const poolResource = ({ projectNumber, poolId }: Pick<ProviderParts, 'projectNumber' | 'poolId'>) =>
  `iam.googleapis.com/projects/${projectNumber}/locations/global/workloadIdentityPools/${poolId}`;

export function bindingMembers(input: GoogleSetupInput): string[] {
  const pool = poolResource(input);
  const ids = [...new Set(input.workflowIds)];
  const values = ids.length
    ? [
        ...ids.map((id) => `attribute.workflow/${id}`),
        ...(input.allowDrafts ? ids.map((id) => `attribute.workflow/draft-${id}`) : []),
      ]
    : ['attribute.kind/workflow', ...(input.allowDrafts ? ['attribute.kind/draft'] : [])];
  return [
    ...values.map((value) => `principalSet://${pool}/${value}`),
    `principal://${pool}/subject/${input.verifySubject}`,
  ];
}

export const serviceAccountProject = (email: string) => email.split('@')[1].replace(/\.iam\.gserviceaccount\.com$/, '');

// gcloud refuses a project number in --project for pools and providers, so they are named by
// full resource name. A binding without --project resolves the service account in gcloud's
// default project and fails with NOT_FOUND there; the email's domain is its project ID.
export function setupCommands(input: GoogleSetupInput): string {
  const email = input.serviceAccountEmail.toLowerCase();
  return [
    `gcloud services enable ${GOOGLE_APIS.join(' ')} --project=${input.projectNumber}`,
    [
      `gcloud iam workload-identity-pools create \\`,
      `  projects/${input.projectNumber}/locations/global/workloadIdentityPools/${input.poolId} \\`,
      `  --display-name="${input.displayName}"`,
    ].join('\n'),
    [
      `gcloud iam workload-identity-pools providers create-oidc \\`,
      `  ${providerResource(input)} \\`,
      `  --issuer-uri="${input.issuerUrl}" \\`,
      `  --attribute-mapping="${input.attributeMapping}"`,
    ].join('\n'),
    ...bindingMembers(input).map((member) =>
      [
        `gcloud iam service-accounts add-iam-policy-binding ${email} \\`,
        `  --project=${serviceAccountProject(email)} --role=roles/iam.workloadIdentityUser \\`,
        `  --member="${member}"`,
      ].join('\n'),
    ),
  ].join('\n\n');
}

export const permissionCommand = (email: string) =>
  [
    `gcloud projects add-iam-policy-binding ${serviceAccountProject(email.toLowerCase())} \\`,
    `  --member=serviceAccount:${email.toLowerCase()} --role=roles/viewer`,
  ].join('\n');
