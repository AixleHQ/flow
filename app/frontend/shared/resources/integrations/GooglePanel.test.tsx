import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { act, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildGoogleActivity, buildGoogleConnection, buildGoogleVerifyResult } from 'test/factories/google';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { GoogleConnection } from './googleActions';
import { GooglePanel } from './GooglePanel';

const VERIFY_ROUTE = 'POST /company/projects/3/cloud_access/google_roles/1/verify';
const POOL = 'iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7';

const openPanel = (connection: GoogleConnection = buildGoogleConnection(), canManage = true) => {
  const { container } = renderPage(<GooglePanel projectId={3} connection={connection} canManage={canManage} />);
  return container;
};

describe('GooglePanel', () => {
  beforeEach(() => vi.clearAllMocks());

  it("says which kind of role suits which task, and sends a person's mail and meetings to Google Workspace", () => {
    const panel = openPanel();

    const kinds = within(panel).getByRole('table', { name: 'Which kind of role' });
    const mail = within(kinds).getByRole('row', { name: /A person’s mail, calendar and meetings/ });
    expect(within(mail).getByText('Their own account')).toBeInTheDocument();
    expect(within(mail).getByRole('link', { name: 'Google Workspace' })).toHaveAttribute(
      'href',
      '/docs/google-workspace',
    );
    expect(within(panel).queryByText(/Bot user|Coming next/)).not.toBeInTheDocument();
    const cloud = within(kinds).getByRole('row', { name: /BigQuery/ });
    expect(within(cloud).getByText('Service account')).toBeInTheDocument();
  });

  it('shows the issuer and the attribute mapping to copy, and the roles', () => {
    const panel = openPanel();

    expect(within(panel).getByText('https://flow.example.com/oidc/9fK2abc')).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy issuer url' })).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy attribute mapping' })).toBeInTheDocument();

    const row = within(panel).getByRole('row', { name: /^reports/ });
    expect(within(row).getByText('reports-agent@acme-flow.iam.gserviceaccount.com')).toBeInTheDocument();
    expect(within(row).getByText('spreadsheets, drive.readonly')).toBeInTheDocument();
    expect(within(row).getByText('60 min')).toBeInTheDocument();
  });

  it('verifies a role and shows the account and scopes the token carries', async () => {
    answerFetch({ [VERIFY_ROUTE]: buildGoogleVerifyResult() });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify reports' }));

    expect(
      await within(panel).findByText(
        'Verified: Google issued a token for reports-agent@acme-flow.iam.gserviceaccount.com with spreadsheets, drive.readonly',
      ),
    ).toBeInTheDocument();
  });

  it('shows why Google refused the role and the member to grant', async () => {
    const result = buildGoogleVerifyResult({
      ok: false,
      account_email: null,
      scopes: [],
      failure: 'trust',
      message: 'reports-agent@acme-flow.iam.gserviceaccount.com does not let this caller act as it.',
    });
    answerFetch({ [VERIFY_ROUTE]: result });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify reports' }));

    expect(await within(panel).findByText(result.message ?? '')).toBeInTheDocument();
    expect(within(panel).getByText(result.member)).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy member' })).toBeInTheDocument();
  });

  it('adds a role with preset and typed scopes, and keeps the form open with the reason when it is refused', async () => {
    const panel = openPanel(buildGoogleConnection({ roles: [] }));
    expect(within(panel).getByText(/No roles yet/)).toBeInTheDocument();

    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));
    expect(within(panel).getByText(/no key stored; reaches what you grant it/)).toBeInTheDocument();
    await userEvent.type(within(panel).getByLabelText('Name'), 'exports');
    await userEvent.type(
      within(panel).getByLabelText('Service account'),
      'exports-agent@acme-flow.iam.gserviceaccount.com',
    );
    await userEvent.type(
      within(panel).getByLabelText('Workload Identity provider'),
      'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow',
    );
    await userEvent.click(within(panel).getByRole('checkbox', { name: 'Sheets' }));
    await userEvent.click(within(panel).getByRole('checkbox', { name: 'BigQuery' }));
    await userEvent.type(within(panel).getByLabelText('Other scopes'), 'devstorage.read_only');
    const lifetime = within(panel).getByLabelText('Token lifetime (seconds)');
    await userEvent.clear(lifetime);
    await userEvent.type(lifetime, '1800');
    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/google_roles',
      {
        google_role: {
          name: 'exports',
          workload_identity_provider:
            'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow',
          service_account_email: 'exports-agent@acme-flow.iam.gserviceaccount.com',
          scopes: ['spreadsheets', 'bigquery', 'devstorage.read_only'],
          token_lifetime_seconds: 1800,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
    const options = vi.mocked(router.post).mock.lastCall?.[2] as {
      onError?: (errors: Record<string, string>) => void;
      onFinish?: () => void;
    };
    act(() => {
      options.onError?.({ serviceAccountEmail: 'Service account email must be a service account email' });
      options.onFinish?.();
    });
    expect(within(panel).getByText('Service account email must be a service account email')).toBeInTheDocument();
    expect(within(panel).getByLabelText('Name')).toHaveValue('exports');
  });

  it('edits a role in place, keeping its scopes', async () => {
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Edit reports' }));
    expect(within(panel).getByRole('checkbox', { name: 'Sheets' })).toBeChecked();
    expect(within(panel).getByRole('checkbox', { name: 'Drive read-only' })).toBeChecked();
    await userEvent.click(within(panel).getByRole('checkbox', { name: 'Drive read-only' }));
    await userEvent.click(within(panel).getByRole('button', { name: 'Save role' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/google_roles/1',
      {
        google_role: {
          name: 'reports',
          workload_identity_provider:
            'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow',
          service_account_email: 'reports-agent@acme-flow.iam.gserviceaccount.com',
          scopes: ['spreadsheets'],
          token_lifetime_seconds: 3600,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('asks before deleting a role', async () => {
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Delete reports' }));
    const confirm = await screen.findByRole('dialog', { name: 'Delete role' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Delete' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/3/cloud_access/google_roles/1', {
      preserveScroll: true,
    });
  });

  it("generates the setup commands for a role's pool, every workflow by default and picked ones when asked", async () => {
    const panel = openPanel();
    const commands = () => within(panel).getByLabelText('Setup commands').textContent ?? '';

    expect(commands()).toContain('--issuer-uri="https://flow.example.com/oidc/9fK2abc"');
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.kind/workflow"`);
    expect(commands()).toContain(`--member="principal://${POOL}/subject/verify:integration:9"`);
    expect(within(panel).queryByRole('combobox', { name: 'Workflows' })).not.toBeInTheDocument();

    await userEvent.click(within(panel).getByRole('checkbox', { name: /Only specific workflows/ }));
    await userEvent.click(within(panel).getByRole('combobox', { name: 'Workflows' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Weekly report' }));
    await userEvent.click(within(panel).getByRole('checkbox', { name: /Allow draft test runs/ }));

    expect(commands()).not.toContain('attribute.kind/workflow');
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.workflow/12"`);
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.workflow/draft-12"`);
    expect(within(panel).getByRole('button', { name: 'Copy commands' })).toBeInTheDocument();
  });

  it('generates the commands for a role not added yet, and names the provider to add it with', async () => {
    const panel = openPanel(buildGoogleConnection({ roles: [] }));

    expect(within(panel).queryByLabelText('Setup commands')).not.toBeInTheDocument();
    await userEvent.type(within(panel).getByLabelText('Project number'), '987654321');
    await userEvent.type(
      within(panel).getByLabelText('Service account email'),
      'exports-agent@acme-flow.iam.gserviceaccount.com',
    );

    expect(within(panel).getByLabelText('Setup commands')).toHaveTextContent(
      'gcloud iam workload-identity-pools create \\ projects/987654321/locations/global/workloadIdentityPools/flow-p3 \\',
    );
    expect(
      within(panel).getByText('projects/987654321/locations/global/workloadIdentityPools/flow-p3/providers/flow'),
    ).toBeInTheDocument();
  });

  it("says the binding only lets steps become the role, and how to grant the account's permissions", () => {
    const panel = openPanel();

    expect(within(panel).getByText('What the role can do')).toBeInTheDocument();
    expect(within(panel).getByText(/The binding only lets steps become the role/)).toBeInTheDocument();
    expect(within(panel).getByLabelText('Permission command for reports')).toHaveTextContent(
      'gcloud projects add-iam-policy-binding acme-flow \\ --member=serviceAccount:reports-agent@acme-flow.iam.gserviceaccount.com --role=roles/viewer',
    );
    expect(
      within(panel).getByText(/shared with reports-agent@acme-flow.iam.gserviceaccount.com like with a person/),
    ).toBeInTheDocument();
    expect(within(panel).getByText(/scopes in Flow also limit which APIs a token reaches/)).toBeInTheDocument();
  });

  it('lists the last tokens issued', () => {
    const panel = openPanel(buildGoogleConnection({ activity: [buildGoogleActivity()] }));

    const row = within(panel).getByRole('row', { name: /Weekly report · Fill the sheet/ });
    expect(within(row).getByRole('link', { name: '#501' })).toHaveAttribute(
      'href',
      '/company/projects/3/workflow_runs/501',
    );
    expect(within(row).getByText('Ada')).toBeInTheDocument();
  });

  it('is read-only for someone who cannot manage it', () => {
    const panel = openPanel(buildGoogleConnection(), false);

    expect(within(panel).getByRole('row', { name: /^reports/ })).toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Add role' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Verify reports' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Delete reports' })).not.toBeInTheDocument();
    expect(within(panel).getByLabelText('Setup commands')).toBeInTheDocument();
  });
});
