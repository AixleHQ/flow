import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { Integration } from '@/types/generated';
import { buildIntegration } from 'test/factories/integration';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { AzureDevopsConnectionModal } from './AzureDevopsConnectionModal';
import type { AzureDevopsProps } from './AzureDevopsConnectModal';

const BASE = '/company/projects/1/integrations';
const LIST = `GET ${BASE}/3/azure_devops_projects`;

const PLATFORM = { id: 'p1', name: 'Customer Platform' };
const OWN_APP = '4f1c2a7b-0000-4000-8000-000000000001';
const ownApp = {
  credentialKind: 'federated' as const,
  clientId: OWN_APP,
  approvedBy: null,
  approvedAt: null,
  serviceHooks: [],
};
const PAYMENTS = { id: 'p2', name: 'Payments' };

const azureConnection = (overrides: Partial<Integration> = {}) =>
  buildIntegration({
    id: 3,
    name: 'contoso/Customer Platform',
    provider: 'azure_devops',
    scopeIndicator: 'project',
    azureAuthMode: 'service_principal',
    azureOrganization: 'contoso',
    azureIdentity: 'Aixle',
    azureProjectIds: ['p1'],
    azureProjectDisplayNames: ['Customer Platform'],
    azureCapabilities: ['repositories.read'],
    connectedBy: { id: 10, name: 'Jane Doe' },
    ...overrides,
  });

const renderModal = (integration: Integration, azureDevops: Partial<AzureDevopsProps> = {}) =>
  renderPage(
    <AzureDevopsConnectionModal
      integration={integration}
      onClose={() => {}}
      basePath={BASE}
      azureDevops={{ enabled: true, ...azureDevops }}
    />,
  );

describe('AzureDevopsConnectionModal', () => {
  beforeEach(() => vi.mocked(router.patch).mockClear());

  it('starts from the projects the connection covers and saves the new set with what agents may do', async () => {
    const user = userEvent.setup();
    answerFetch({ [LIST]: { projects: [PLATFORM, PAYMENTS] } });
    renderModal(azureConnection());

    expect(screen.getByRole('checkbox', { name: 'Customer Platform' })).toBeChecked();
    await user.click(await screen.findByRole('checkbox', { name: 'Payments' }));
    await user.click(screen.getByRole('checkbox', { name: /Open and edit pull requests/ }));
    await user.click(screen.getByRole('button', { name: 'Save' }));

    expect(router.patch).toHaveBeenCalledWith(
      `${BASE}/3`,
      { azureProjectIds: ['p1', 'p2'], enabledCapabilities: ['repositories.read', 'pull_requests.write'] },
      expect.anything(),
    );
  });

  // Widening what the organization approved needs its administrator: the same
  // proof as connecting, sent before the connection is pointed at the project.
  it('approves a project the organization has not approved yet with an administrator token, then saves', async () => {
    const user = userEvent.setup();
    const fetchSpy = answerFetch({
      [LIST]: { projects: [PLATFORM] },
      [`POST ${BASE}/azure_devops_inspect`]: {
        organization: 'contoso',
        tenantId: 't',
        identity: 'grace@contoso.com',
        alreadyBound: true,
        projects: [PLATFORM, PAYMENTS],
      },
      [`POST ${BASE}/azure_devops_connect`]: { integrationId: 3 },
    });
    renderModal(azureConnection());

    await user.click(await screen.findByRole('button', { name: 'Approve more projects' }));
    await user.type(screen.getByLabelText(/administrator personal access token/), 'admin-pat');
    await user.click(screen.getByRole('button', { name: /List the organization's projects/ }));
    const payments = await screen.findByRole('checkbox', { name: /Payments/ });
    expect(screen.getByText('Needs approval')).toBeInTheDocument();
    await user.click(payments);
    await user.click(screen.getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(router.patch).toHaveBeenCalled());
    const connect = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/azure_devops_connect'));
    expect(JSON.parse(String(connect?.[1]?.body))).toEqual({
      organization: 'contoso',
      personal_access_token: 'admin-pat',
      project_ids: ['p2'],
    });
    expect(vi.mocked(router.patch).mock.calls[0][1]).toEqual({
      azureProjectIds: ['p1', 'p2'],
      enabledCapabilities: ['repositories.read'],
    });
  });

  it('cannot save a project that needs approval until an administrator proves it', async () => {
    const user = userEvent.setup();
    answerFetch({
      [LIST]: { projects: [PLATFORM] },
      [`POST ${BASE}/azure_devops_inspect`]: {
        organization: 'contoso',
        tenantId: 't',
        identity: 'grace@contoso.com',
        alreadyBound: true,
        projects: [PLATFORM, PAYMENTS],
      },
    });
    renderModal(azureConnection());

    await user.click(await screen.findByRole('button', { name: 'Approve more projects' }));
    const token = screen.getByLabelText(/administrator personal access token/);
    await user.type(token, 'admin-pat');
    await user.click(screen.getByRole('button', { name: /List the organization's projects/ }));
    await user.click(await screen.findByRole('checkbox', { name: /Payments/ }));
    await user.clear(token);

    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
    expect(screen.getByText(/A project you ticked needs approval/)).toBeInTheDocument();
  });

  it('says inside the dialog why a project could not be removed', async () => {
    const user = userEvent.setup();
    vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
      (options as { onError?: (errors: Record<string, string>) => void }).onError?.({
        azure_project_ids: 'Payments is still used by repository web (Payments). Remove those first, then the project.',
      });
    });
    answerFetch({ [LIST]: { projects: [PLATFORM, PAYMENTS] } });
    renderModal(
      azureConnection({ azureProjectIds: ['p1', 'p2'], azureProjectDisplayNames: ['Customer Platform', 'Payments'] }),
    );

    await user.click(screen.getByRole('checkbox', { name: 'Payments' }));
    await user.click(screen.getByRole('button', { name: 'Save' }));

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'Payments is still used by repository web (Payments). Remove those first, then the project.',
    );
    expect(screen.getByRole('dialog', { name: 'Edit Azure DevOps connection' })).toBeInTheDocument();
  });

  it('names what Azure granted the application and how each project’s Service Hooks stand', async () => {
    answerFetch({ [LIST]: { projects: [PLATFORM] } });
    renderModal(azureConnection(), {
      webhooksEnabled: true,
      connections: {
        '3': {
          credentialKind: 'shared_app',
          clientId: null,
          approvedBy: 'Grace Hopper',
          approvedAt: null,
          serviceHooks: [
            { projectId: 'p1', eventType: 'git.pullrequest.updated', status: 'active', errorCode: null },
            { projectId: 'p1', eventType: 'build.complete', status: 'failing', errorCode: 'unauthorized' },
          ],
        },
      },
    });

    expect(
      screen.getByText(/Aixle's application is in contoso with a Basic access level .* \(approved by Grace Hopper\)/),
    ).toBeInTheDocument();
    expect(await screen.findByText('Service Hooks not delivering: build.complete (unauthorized)')).toBeInTheDocument();
  });

  // The customer's own app is let into a project by the setup script, and its own
  // token is the approval: no administrator signs in to Flow.
  it('approves a project for your own Entra app with the setup script and the app itself, then saves', async () => {
    const user = userEvent.setup();
    const fetchSpy = answerFetch({
      [LIST]: { projects: [PLATFORM] },
      [`POST ${BASE}/azure_devops_federated_script`]: { script: '#!/usr/bin/env bash' },
      [`POST ${BASE}/azure_devops_federated_inspect`]: {
        organization: 'contoso',
        tenantId: 't',
        alreadyBound: true,
        movesFromSharedApp: false,
        projects: [PLATFORM, PAYMENTS],
        permissions: null,
      },
      [`POST ${BASE}/azure_devops_federated_connect`]: { installationId: 7 },
    });
    renderModal(azureConnection(), { connections: { '3': ownApp } });

    expect(screen.getByText(/Your own Entra app \(4f1c2a7b…\) acts in contoso/)).toBeInTheDocument();
    expect(screen.queryByText(/Basic access level/)).not.toBeInTheDocument();
    await user.click(await screen.findByRole('button', { name: 'Approve more projects' }));
    expect(screen.queryByRole('link', { name: 'Sign in with Microsoft' })).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Show setup script' }));
    expect(await screen.findByText('#!/usr/bin/env bash')).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: "List your app's projects" }));
    await user.click(await screen.findByRole('checkbox', { name: /Payments/ }));
    await user.click(screen.getByRole('button', { name: 'Save' }));

    await waitFor(() => expect(router.patch).toHaveBeenCalled());
    const connect = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/azure_devops_federated_connect'));
    expect(JSON.parse(String(connect?.[1]?.body))).toEqual({
      organization: 'contoso',
      client_id: OWN_APP,
      project_ids: ['p2'],
    });
    expect(vi.mocked(router.patch).mock.calls[0][1]).toEqual({
      azureProjectIds: ['p1', 'p2'],
      enabledCapabilities: ['repositories.read'],
    });
  });

  it('says when your own Entra app reaches no project beyond the ones connected', async () => {
    const user = userEvent.setup();
    answerFetch({
      [LIST]: { projects: [PLATFORM] },
      [`POST ${BASE}/azure_devops_federated_inspect`]: {
        organization: 'contoso',
        tenantId: 't',
        alreadyBound: true,
        movesFromSharedApp: false,
        projects: [PLATFORM],
        permissions: null,
      },
    });
    renderModal(azureConnection(), { connections: { '3': ownApp } });

    await user.click(await screen.findByRole('button', { name: 'Approve more projects' }));
    await user.click(screen.getByRole('button', { name: "List your app's projects" }));

    expect(await screen.findByText(/Your app reaches no other project in contoso yet/)).toBeInTheDocument();
  });

  it('marks a covered project the connection can no longer read, so it can be removed', async () => {
    answerFetch({ [LIST]: { projects: [] } });
    renderModal(azureConnection());

    const dialog = screen.getByRole('dialog', { name: 'Edit Azure DevOps connection' });
    expect(await within(dialog).findByText('Not reachable')).toBeInTheDocument();
  });

  // A token connection has no approved set: the token owner's own access is the
  // boundary, so every project it can read is offered without approval.
  it('offers a token connection every project its token reads, and says whose access that is', async () => {
    const user = userEvent.setup();
    answerFetch({ [LIST]: { projects: [PLATFORM, PAYMENTS] } });
    renderModal(azureConnection({ azureAuthMode: 'pat', azureIdentity: null }));

    expect(screen.getByText(/Acts as Jane Doe through their personal access token/)).toBeInTheDocument();
    await user.click(await screen.findByRole('checkbox', { name: 'Payments' }));
    expect(screen.queryByText('Needs approval')).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Approve more projects' })).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Save' }));

    expect(vi.mocked(router.patch).mock.calls[0][1]).toEqual({
      azureProjectIds: ['p1', 'p2'],
      enabledCapabilities: ['repositories.read'],
    });
  });
});
