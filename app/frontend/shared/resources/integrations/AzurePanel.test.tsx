import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { act, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import {
  AZURE_CLIENT,
  buildAzureActivity,
  buildAzureConnection,
  buildAzureRole,
  buildAzureVerifyResult,
} from 'test/factories/azure';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { AzureConnection } from './azureActions';
import { AzurePanel } from './AzurePanel';

const VERIFY_ROUTE = 'POST /company/projects/3/cloud_access/azure_roles/1/verify';
const ISSUER = 'https://flow.example.com/oidc/9fK2abc';

const openPanel = (connection: AzureConnection = buildAzureConnection(), canManage = true) => {
  const { container } = renderPage(<AzurePanel projectId={3} connection={connection} canManage={canManage} />);
  return container;
};

describe('AzurePanel', () => {
  beforeEach(() => vi.clearAllMocks());

  it('shows the issuer and audience to copy, and says how Entra matches them', () => {
    const panel = openPanel();

    expect(within(panel).getByText(ISSUER)).toBeInTheDocument();
    expect(within(panel).getByText('api://AzureADTokenExchange')).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy issuer url' })).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy audience' })).toBeInTheDocument();
    expect(within(panel).getByText(/exactly and case-sensitively/)).toBeInTheDocument();
    expect(within(panel).getByText(/at most 20 federated credentials/)).toBeInTheDocument();
    expect(within(panel).getByText(/can take a minute to apply/)).toBeInTheDocument();
  });

  it('lists each role with its subject and the command that trusts it on an app registration', () => {
    const panel = openPanel();

    const row = within(panel).getByRole('row', { name: /^ops/ });
    expect(within(row).getByText('App registration')).toBeInTheDocument();
    expect(within(row).getByText(AZURE_CLIENT)).toBeInTheDocument();
    expect(within(row).getByText('60 min')).toBeInTheDocument();
    expect(within(panel).getByText('azure-role:1')).toBeInTheDocument();
    expect(within(panel).getByLabelText('Federated credential for ops')).toHaveTextContent(
      `az ad app federated-credential create \\ --id ${AZURE_CLIENT} \\ --parameters '{"name":"flow-ops","issuer":"${ISSUER}","subject":"azure-role:1","audiences":["api://AzureADTokenExchange"]}'`,
    );
    expect(within(panel).getByRole('button', { name: 'Copy command for ops' })).toBeInTheDocument();
  });

  it('gives a managed identity the identity command, with its name and group left to fill in', () => {
    const panel = openPanel(
      buildAzureConnection({ roles: [buildAzureRole({ kind: 'managed_identity', name: 'deployer' })] }),
    );

    const command = within(panel).getByLabelText('Federated credential for deployer');
    expect(command).toHaveTextContent('az identity federated-credential create \\ --name flow-deployer \\');
    expect(command).toHaveTextContent('--identity-name <IDENTITY_NAME> \\ --resource-group <RESOURCE_GROUP> \\');
    expect(command).toHaveTextContent(
      `--issuer ${ISSUER} \\ --subject azure-role:1 \\ --audiences api://AzureADTokenExchange`,
    );
  });

  it('verifies a role and names the subscriptions the identity sees', async () => {
    answerFetch({ [VERIFY_ROUTE]: buildAzureVerifyResult() });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify ops' }));

    expect(
      await within(panel).findByText(
        'Verified: Entra issued a token; the identity sees Production (9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d)',
      ),
    ).toBeInTheDocument();
  });

  it('shows what the identity may do: its Graph permissions and each role assignment with its actions', async () => {
    const actions = ['a/1', 'a/2', 'a/3', 'a/4', 'a/5', 'a/6', 'a/7'];
    answerFetch({
      [VERIFY_ROUTE]: buildAzureVerifyResult({
        graph_permissions: ['Organization.Read.All', 'User.Read.All'],
        role_assignments: [
          { role: 'Reader', scope: '/subscriptions/9a8b', actions: ['*/read'], data_actions: [] },
          { role: 'Ops', scope: '/subscriptions/9a8b/resourceGroups/rg', actions, data_actions: ['blobs/read'] },
        ],
      }),
    });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify ops' }));

    expect(await within(panel).findByText('Microsoft Graph: Organization.Read.All, User.Read.All')).toBeInTheDocument();
    expect(within(panel).getByText(/Azure: Reader on \/subscriptions\/9a8b:/)).toHaveTextContent(
      'Azure: Reader on /subscriptions/9a8b: */read',
    );
    const ops = within(panel).getByText(/Azure: Ops on \/subscriptions\/9a8b\/resourceGroups\/rg:/);
    expect(ops).toHaveTextContent('a/1, a/2, a/3, a/4, a/5 +2 more; data: blobs/read');
    await userEvent.click(within(ops).getByRole('button', { name: '+2 more' }));
    expect(ops).toHaveTextContent('a/1, a/2, a/3, a/4, a/5, a/6, a/7; data: blobs/read');
  });

  it('says plainly when the identity has no permissions yet, or Flow could not read them', async () => {
    answerFetch({ [VERIFY_ROUTE]: buildAzureVerifyResult({ graph_permissions: [], role_assignments: null }) });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify ops' }));

    expect(
      await within(panel).findByText(
        'Microsoft Graph: no application permissions yet. See What the role can do below.',
      ),
    ).toBeInTheDocument();
    expect(within(panel).getByText(/it may not read its own role assignments/)).toBeInTheDocument();
  });

  it('says the federated credential only lets steps become the role, and how to grant it permissions', () => {
    const panel = openPanel(
      buildAzureConnection({
        roles: [
          buildAzureRole(),
          buildAzureRole({
            id: 2,
            name: 'deployer',
            kind: 'managed_identity',
            subscriptionId: '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d',
          }),
        ],
      }),
    );

    expect(within(panel).getAllByText('What the role can do')).toHaveLength(2);
    expect(within(panel).getAllByText(/The federated credential only lets steps become the role/)).toHaveLength(2);
    expect(within(panel).getByLabelText('Permission command for ops')).toHaveTextContent(
      `az role assignment create \\ --assignee ${AZURE_CLIENT} --role Reader \\ --scope /subscriptions/<SUBSCRIPTION_ID>`,
    );
    expect(within(panel).getByLabelText('Permission command for deployer')).toHaveTextContent(
      '--scope /subscriptions/9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d',
    );
    expect(
      within(panel).getByText(/application permissions on the app registration, with admin consent/),
    ).toBeInTheDocument();
    expect(within(panel).getByText(/a managed identity gets through the Graph API only/)).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy permission command for ops' })).toBeInTheDocument();
  });

  it('says what Entra refused', async () => {
    const result = buildAzureVerifyResult({
      ok: false,
      subscriptions: [],
      failure: 'trust',
      message: `The identity ${AZURE_CLIENT} has no federated credential.`,
    });
    answerFetch({ [VERIFY_ROUTE]: result });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify ops' }));

    expect(await within(panel).findByText(result.message ?? '')).toBeInTheDocument();
  });

  it('adds a role, and keeps the form open with the reason against its field when it is refused', async () => {
    const panel = openPanel(buildAzureConnection({ roles: [] }));
    expect(within(panel).getByText(/No roles yet/)).toBeInTheDocument();

    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));
    await userEvent.type(within(panel).getByLabelText('Name'), 'deployer');
    await userEvent.click(within(panel).getByRole('combobox', { name: 'Identity' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Managed identity' }));
    await userEvent.type(within(panel).getByLabelText('Tenant ID'), '0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c');
    await userEvent.type(within(panel).getByLabelText('Client ID'), AZURE_CLIENT);
    await userEvent.type(within(panel).getByLabelText('Subscription ID'), '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d');
    const lifetime = within(panel).getByLabelText('Token lifetime (seconds)');
    await userEvent.clear(lifetime);
    await userEvent.type(lifetime, '1800');
    await userEvent.click(within(panel).getByRole('switch', { name: /Allow draft test runs/ }));
    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/azure_roles',
      {
        azure_role: {
          name: 'deployer',
          kind: 'managed_identity',
          tenant_id: '0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c',
          client_id: AZURE_CLIENT,
          subscription_id: '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d',
          token_lifetime_seconds: 1800,
          allow_drafts: true,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
    const options = vi.mocked(router.post).mock.lastCall?.[2] as {
      onError?: (errors: Record<string, string>) => void;
      onFinish?: () => void;
    };
    act(() => {
      options.onError?.({ clientId: 'Client must be the application (client) ID, a GUID' });
      options.onFinish?.();
    });
    expect(within(panel).getByText('Client must be the application (client) ID, a GUID')).toBeInTheDocument();
    expect(within(panel).getByLabelText('Name')).toHaveValue('deployer');
  });

  it('edits a role in place', async () => {
    const panel = openPanel(buildAzureConnection({ roles: [buildAzureRole({ allowDrafts: true })] }));

    await userEvent.click(within(panel).getByRole('button', { name: 'Edit ops' }));
    expect(within(panel).getByRole('switch', { name: /Allow draft test runs/ })).toBeChecked();
    await userEvent.click(within(panel).getByRole('switch', { name: /Allow draft test runs/ }));
    await userEvent.click(within(panel).getByRole('button', { name: 'Save role' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/azure_roles/1',
      {
        azure_role: {
          name: 'ops',
          kind: 'app_registration',
          tenant_id: '0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c',
          client_id: AZURE_CLIENT,
          subscription_id: '',
          token_lifetime_seconds: 3600,
          allow_drafts: false,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('asks before deleting a role', async () => {
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Delete ops' }));
    const confirm = await screen.findByRole('dialog', { name: 'Delete role' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Delete' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/3/cloud_access/azure_roles/1', {
      preserveScroll: true,
    });
  });

  it('lists the last credentials issued, an access token or the assertion itself', () => {
    const panel = openPanel(
      buildAzureConnection({
        activity: [
          buildAzureActivity(),
          buildAzureActivity({ id: 2, resource: null, workflowRunId: 602, stepName: 'Apply Terraform' }),
        ],
      }),
    );

    const token = within(panel).getByRole('row', { name: /Nightly cleanup · Remove stale disks/ });
    expect(within(token).getByText('Token for https://management.azure.com')).toBeInTheDocument();
    expect(within(token).getByRole('link', { name: '#601' })).toHaveAttribute(
      'href',
      '/company/projects/3/workflow_runs/601',
    );
    expect(within(token).getByText('Ada')).toBeInTheDocument();
    const assertion = within(panel).getByRole('row', { name: /Nightly cleanup · Apply Terraform/ });
    expect(within(assertion).getByText('Signed assertion')).toBeInTheDocument();
  });

  it('is read-only for someone who cannot manage it, and still shows the command', () => {
    const panel = openPanel(buildAzureConnection(), false);

    expect(within(panel).getByRole('row', { name: /^ops/ })).toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Add role' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Verify ops' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Delete ops' })).not.toBeInTheDocument();
    expect(within(panel).getByLabelText('Federated credential for ops')).toBeInTheDocument();
  });
});
