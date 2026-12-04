import { describe, expect, it } from 'vitest';

import {
  bindingMembers,
  isPoolOrProviderId,
  isProjectNumber,
  isServiceAccountEmail,
  parseProvider,
  providerResource,
  setupCommands,
} from './googleTrust';

const POOL = 'iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7';

const input = {
  projectNumber: '123456789',
  poolId: 'flow-p7',
  providerId: 'flow',
  issuerUrl: 'https://flow.example.com/oidc/9fK2abc',
  attributeMapping:
    'google.subject=assertion.sub,attribute.kind=assertion.flow_kind,attribute.workflow=assertion.flow_workflow',
  serviceAccountEmail: 'reports-agent@acme-flow.iam.gserviceaccount.com',
  verifySubject: 'verify:integration:9',
  displayName: 'Aixle Flow project 7',
  workflowIds: [],
  allowDrafts: false,
};

describe('googleTrust', () => {
  it("reads a provider's resource name in every form Google prints it", () => {
    const parts = { projectNumber: '123456789', poolId: 'flow-p7', providerId: 'flow' };
    const resource = 'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow';

    expect(parseProvider(resource)).toEqual(parts);
    expect(parseProvider(`//iam.googleapis.com/${resource}`)).toEqual(parts);
    expect(parseProvider(`https://iam.googleapis.com/${resource}`)).toEqual(parts);
    expect(parseProvider('projects/acme/locations/global/workloadIdentityPools/flow-p7/providers/flow')).toBeNull();
    expect(providerResource(parts)).toBe(resource);
  });

  it('trusts every workflow of the project and Verify by default', () => {
    expect(bindingMembers(input)).toEqual([
      `principalSet://${POOL}/attribute.kind/workflow`,
      `principal://${POOL}/subject/verify:integration:9`,
    ]);
    expect(bindingMembers({ ...input, allowDrafts: true })).toEqual([
      `principalSet://${POOL}/attribute.kind/workflow`,
      `principalSet://${POOL}/attribute.kind/draft`,
      `principal://${POOL}/subject/verify:integration:9`,
    ]);
  });

  it('names each picked workflow, and its drafts only when draft test runs are allowed', () => {
    expect(bindingMembers({ ...input, workflowIds: [12, 14, 12], allowDrafts: true })).toEqual([
      `principalSet://${POOL}/attribute.workflow/12`,
      `principalSet://${POOL}/attribute.workflow/14`,
      `principalSet://${POOL}/attribute.workflow/draft-12`,
      `principalSet://${POOL}/attribute.workflow/draft-14`,
      `principal://${POOL}/subject/verify:integration:9`,
    ]);
  });

  it('enables the APIs, creates the pool and the provider, and binds every member', () => {
    const commands = setupCommands({
      ...input,
      serviceAccountEmail: 'Reports-Agent@acme-flow.iam.gserviceaccount.com',
    });

    expect(commands).toContain(
      'gcloud services enable iamcredentials.googleapis.com sts.googleapis.com --project=123456789',
    );
    expect(commands).toContain(
      'gcloud iam workload-identity-pools create \\\n  projects/123456789/locations/global/workloadIdentityPools/flow-p7 \\\n  --display-name="Aixle Flow project 7"',
    );
    expect(commands).toContain(
      'providers create-oidc \\\n  projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow \\',
    );
    expect(commands).toContain('--issuer-uri="https://flow.example.com/oidc/9fK2abc"');
    expect(commands).toContain(`--attribute-mapping="${input.attributeMapping}"`);
    expect(
      commands.match(
        /add-iam-policy-binding reports-agent@acme-flow\.iam\.gserviceaccount\.com \\\n {2}--project=acme-flow /g,
      ),
    ).toHaveLength(2);
    expect(commands).toContain(`--member="principalSet://${POOL}/attribute.kind/workflow"`);
    expect(commands).toContain(`--member="principal://${POOL}/subject/verify:integration:9"`);
  });

  it('checks the values a person types', () => {
    expect(isProjectNumber('123456789')).toBe(true);
    expect(isProjectNumber('acme-flow')).toBe(false);
    expect(isPoolOrProviderId('flow-p7')).toBe(true);
    expect(isPoolOrProviderId('Flow_P7')).toBe(false);
    expect(isServiceAccountEmail('reports-agent@acme-flow.iam.gserviceaccount.com')).toBe(true);
    expect(isServiceAccountEmail('someone@acme.com')).toBe(false);
  });
});
