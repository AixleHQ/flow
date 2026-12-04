import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { act, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import {
  buildGoogleActivity,
  buildGoogleConnection,
  buildGoogleProps,
  buildGoogleRole,
  buildGoogleVerifyResult,
} from 'test/factories/google';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { GoogleProps } from './googleActions';
import { GoogleDialog } from './GoogleDialog';

const VERIFY_ROUTE = 'POST /company/projects/3/google/roles/1/verify';
const POOL = 'iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7';

const openDialog = async (google: GoogleProps = buildGoogleProps()) => {
  renderPage(<GoogleDialog opened onClose={vi.fn()} projectId={3} google={google} />);
  return screen.findByRole('dialog', { name: 'Google Workspace & Cloud' });
};

describe('GoogleDialog', () => {
  beforeEach(() => vi.clearAllMocks());

  it('says which kind of role suits which task, with bot users still to come', async () => {
    const dialog = await openDialog();

    const kinds = within(dialog).getByRole('table', { name: 'Which kind of role' });
    const mail = within(kinds).getByRole('row', { name: /Read, label and send mail/ });
    expect(within(mail).getByText('Bot user')).toBeInTheDocument();
    expect(within(mail).getByText('Coming next')).toBeInTheDocument();
    const cloud = within(kinds).getByRole('row', { name: /BigQuery/ });
    expect(within(cloud).getByText('Service account')).toBeInTheDocument();
  });

  it('shows the issuer and the attribute mapping to copy, and the roles', async () => {
    const dialog = await openDialog();

    expect(within(dialog).getByText('https://flow.example.com/oidc/9fK2abc')).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Copy issuer url' })).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Copy attribute mapping' })).toBeInTheDocument();

    const row = within(dialog).getByRole('row', { name: /^reports/ });
    expect(within(row).getByText('reports-agent@acme-flow.iam.gserviceaccount.com')).toBeInTheDocument();
    expect(within(row).getByText('spreadsheets, drive.readonly')).toBeInTheDocument();
    expect(within(row).getByText('60 min')).toBeInTheDocument();
  });

  it('verifies a role and shows the account and scopes the token carries', async () => {
    answerFetch({ [VERIFY_ROUTE]: buildGoogleVerifyResult() });
    const dialog = await openDialog();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Verify reports' }));

    expect(
      await within(dialog).findByText(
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
    const dialog = await openDialog();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Verify reports' }));

    expect(await within(dialog).findByText(result.message ?? '')).toBeInTheDocument();
    expect(within(dialog).getByText(result.member)).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Copy member' })).toBeInTheDocument();
  });

  it('adds a role with preset and typed scopes, and keeps the form open with the reason when it is refused', async () => {
    const dialog = await openDialog(buildGoogleProps({ connection: buildGoogleConnection({ roles: [] }) }));
    expect(within(dialog).getByText(/No roles yet/)).toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Add role' }));
    expect(within(dialog).getByText(/no key stored; reaches what you grant it/)).toBeInTheDocument();
    await userEvent.type(within(dialog).getByLabelText('Name'), 'exports');
    await userEvent.type(
      within(dialog).getByLabelText('Service account'),
      'exports-agent@acme-flow.iam.gserviceaccount.com',
    );
    await userEvent.type(
      within(dialog).getByLabelText('Workload Identity provider'),
      'projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow',
    );
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'Sheets' }));
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'BigQuery' }));
    await userEvent.type(within(dialog).getByLabelText('Other scopes'), 'devstorage.read_only');
    const lifetime = within(dialog).getByLabelText('Token lifetime (seconds)');
    await userEvent.clear(lifetime);
    await userEvent.type(lifetime, '1800');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Add role' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/google/roles',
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
    expect(within(dialog).getByText('Service account email must be a service account email')).toBeInTheDocument();
    expect(within(dialog).getByLabelText('Name')).toHaveValue('exports');
  });

  it('edits a role in place, keeping its scopes', async () => {
    const dialog = await openDialog();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Edit reports' }));
    expect(within(dialog).getByRole('checkbox', { name: 'Sheets' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Drive read-only' })).toBeChecked();
    await userEvent.click(within(dialog).getByRole('checkbox', { name: 'Drive read-only' }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Save role' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/3/google/roles/1',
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
    const dialog = await openDialog();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Delete reports' }));
    const confirm = await screen.findByRole('dialog', { name: 'Delete role' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Delete' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/3/google/roles/1', { preserveScroll: true });
  });

  it("generates the setup commands for a role's pool, every workflow by default and picked ones when asked", async () => {
    const dialog = await openDialog();
    const commands = () => within(dialog).getByLabelText('Setup commands').textContent ?? '';

    expect(commands()).toContain('--issuer-uri="https://flow.example.com/oidc/9fK2abc"');
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.kind/workflow"`);
    expect(commands()).toContain(`--member="principal://${POOL}/subject/verify:integration:9"`);
    expect(within(dialog).queryByRole('combobox', { name: 'Workflows' })).not.toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('checkbox', { name: /Only specific workflows/ }));
    await userEvent.click(within(dialog).getByRole('combobox', { name: 'Workflows' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Weekly report' }));
    await userEvent.click(within(dialog).getByRole('checkbox', { name: /Allow draft test runs/ }));

    expect(commands()).not.toContain('attribute.kind/workflow');
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.workflow/12"`);
    expect(commands()).toContain(`--member="principalSet://${POOL}/attribute.workflow/draft-12"`);
    expect(within(dialog).getByRole('button', { name: 'Copy commands' })).toBeInTheDocument();
  });

  it('generates the commands for a role not added yet, and names the provider to add it with', async () => {
    const dialog = await openDialog(buildGoogleProps({ connection: buildGoogleConnection({ roles: [] }) }));

    expect(within(dialog).queryByLabelText('Setup commands')).not.toBeInTheDocument();
    await userEvent.type(within(dialog).getByLabelText('Project number'), '987654321');
    await userEvent.type(
      within(dialog).getByLabelText('Service account email'),
      'exports-agent@acme-flow.iam.gserviceaccount.com',
    );

    expect(within(dialog).getByLabelText('Setup commands')).toHaveTextContent(
      'gcloud iam workload-identity-pools create \\ projects/987654321/locations/global/workloadIdentityPools/flow-p3 \\',
    );
    expect(
      within(dialog).getByText('projects/987654321/locations/global/workloadIdentityPools/flow-p3/providers/flow'),
    ).toBeInTheDocument();
  });

  it('lists the last tokens issued', async () => {
    const dialog = await openDialog(
      buildGoogleProps({ connection: buildGoogleConnection({ activity: [buildGoogleActivity()] }) }),
    );

    const row = within(dialog).getByRole('row', { name: /Weekly report · Fill the sheet/ });
    expect(within(row).getByRole('link', { name: '#501' })).toHaveAttribute(
      'href',
      '/company/projects/3/workflow_runs/501',
    );
    expect(within(row).getByText('Ada')).toBeInTheDocument();
  });

  it('is read-only for someone who cannot manage it', async () => {
    const dialog = await openDialog(buildGoogleProps({ canManage: false }));

    expect(within(dialog).getByRole('row', { name: /^reports/ })).toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Add role' })).not.toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Verify reports' })).not.toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Delete reports' })).not.toBeInTheDocument();
    expect(within(dialog).getByLabelText('Setup commands')).toBeInTheDocument();
  });

  it('says a disconnected issuer is refused, and reconnects', async () => {
    const dialog = await openDialog(
      buildGoogleProps({ connection: buildGoogleConnection({ status: 'inactive', roles: [buildGoogleRole()] }) }),
    );

    expect(within(dialog).getByText(/Google refuses every token from this project/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Reconnect' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/google/connect',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });
});
