import type { Integration } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';

export interface AzureDevopsProject {
  id: string;
  name: string;
}

/** What Azure granted one connection, as far as Flow recorded it. */
export interface AzureConnectionGrant {
  /** `federated` is the customer's own Entra app; `shared_app` is Aixle's. Null on a token connection. */
  credentialKind: 'shared_app' | 'federated' | null;
  /** The customer's own app, which the setup script names. Null unless federated. */
  clientId: string | null;
  approvedBy: string | null;
  approvedAt: string | null;
  serviceHooks: { projectId: string; eventType: string; status: string; errorCode: string | null }[];
}

export interface Inspection {
  organization: string;
  tenantId: string;
  identity: string | null;
  alreadyBound: boolean;
  projects: AzureDevopsProject[];
}

// Mirrors AzureDevops::IntegrationService::ALL_CAPABILITIES. These are Aixle's
// operation profile, not Azure's ACLs: unticking one stops the request being
// sent at all, while Azure independently decides whether the identity may
// perform the ones that are sent.
export const AZURE_CAPABILITIES: { value: string; label: string; short: string; hint: string }[] = [
  {
    value: 'repositories.read',
    label: 'Clone and push repositories',
    short: 'clone and push',
    hint: "Azure's permissions decide what may be pushed",
  },
  {
    value: 'pull_requests.write',
    label: 'Open and edit pull requests',
    short: 'open pull requests',
    hint: 'Never completes or merges one',
  },
  {
    value: 'pull_request_threads.write',
    label: 'Reply in review threads',
    short: 'reply in reviews',
    hint: 'Comment and resolve discussions',
  },
  {
    value: 'work_items.read',
    label: 'Read work items',
    short: 'read work items',
    hint: 'Azure Boards tasks and comments',
  },
  { value: 'work_items.write', label: 'Edit work items', short: 'edit work items', hint: 'Create, update and comment' },
  {
    value: 'builds.read',
    label: 'Read pipeline builds',
    short: 'read builds',
    hint: 'Build results and branch policy status',
  },
  {
    value: 'pull_requests.complete',
    label: 'Complete pull requests',
    short: 'complete pull requests',
    hint: 'Merging. Branch policies still apply and are never bypassed',
  },
];

// Mirrors AzureDevops::IntegrationService::DEFAULT_CAPABILITIES — all of them,
// merging included. Azure's branch policies decide whether a merge is allowed;
// this list decides only which requests Aixle sends at all.
export const DEFAULT_AZURE_CAPABILITIES = AZURE_CAPABILITIES.map((c) => c.value);

export const capabilitiesChanged = (capabilities: string[]) =>
  capabilities.length !== DEFAULT_AZURE_CAPABILITIES.length ||
  capabilities.some((c) => !DEFAULT_AZURE_CAPABILITIES.includes(c));

export const azureCapabilitySummary = (enabled: string[]) =>
  AZURE_CAPABILITIES.filter((c) => enabled.includes(c.value)).map((c) => c.short);

export const azureGrantSummary = (integration: Integration, grant: AzureConnectionGrant | undefined) => {
  if (integration.azureAuthMode === 'pat') {
    return `Acts as ${integration.connectedBy.name} through their personal access token: Azure applies that person's own permissions, and Flow cannot read the token's scopes.`;
  }
  const approval = [
    grant?.approvedBy ? ` by ${grant.approvedBy}` : '',
    grant?.approvedAt ? ` on ${formatDateMedium(grant.approvedAt)}` : '',
  ].join('');
  if (grant?.credentialKind === 'federated') {
    return `Your own Entra app${grant.clientId ? ` (${grant.clientId.slice(0, 8)}…)` : ''} acts in ${integration.azureOrganization ?? 'the organization'}${approval ? `, connected${approval}` : ''}. It has what your Azure DevOps administrator granted it with the setup script, the Contributors group or only what Aixle needs; Flow granted it nothing. Test connection checks its permissions in each project and names any that are missing.`;
  }
  return `Aixle's application is in ${integration.azureOrganization ?? 'the organization'} with a Basic access level and is a Contributor in each project approved for it${approval ? ` (approved${approval})` : ''}. Azure's own permissions decide what it may do there.`;
};

// The onboarding endpoints answer JSON rather than an Inertia redirect, because
// the dialogs keep their state across the steps.
export const postJson = async (url: string, body: Record<string, unknown>) => {
  const token = document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content ?? '';
  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token, Accept: 'application/json' },
    body: JSON.stringify(body),
  });
  const payload = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(payload.message || 'Azure DevOps rejected the request');
  return payload;
};
