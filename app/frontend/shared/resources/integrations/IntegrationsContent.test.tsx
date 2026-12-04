import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { notifications } from '@mantine/notifications';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import type { Integration } from '@/types/generated';
import { buildAwsOidcConnection, buildAwsOidcProps } from 'test/factories/awsOidc';
import { buildChatChannel, buildChatConnectCode, buildConnectedChatChannel } from 'test/factories/chatChannel';
import { buildGoogleConnection, buildGoogleProps } from 'test/factories/google';
import { buildIntegration } from 'test/factories/integration';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { type AwsOidcProps, type GoogleProps, type InsightsProps, IntegrationsContent } from './IntegrationsContent';

const settingsProps = { settings: { githubAppSlug: 'aixle-app' } };

const makeIntegration = (overrides: Partial<Integration> = {}): Integration =>
  buildIntegration({
    id: 1,
    name: 'Acme GitHub',
    provider: 'github',
    status: 'active',
    scopeIndicator: 'company',
    githubUrl: null,
    connectedBy: { id: 10, name: 'Jane Doe' },
    createdAt: '2026-01-15T10:00:00Z',
    ...overrides,
  });

describe('IntegrationsContent', () => {
  it('renders the title and a row for each seeded integration', () => {
    renderPage(
      <IntegrationsContent
        title="Company Integrations"
        basePath="/company/integrations"
        integrations={[
          makeIntegration({ id: 1, name: 'Acme GitHub' }),
          makeIntegration({ id: 2, name: 'Acme GitLab', provider: 'gitlab' }),
        ]}
      />,
      { props: settingsProps },
    );

    expect(screen.getByRole('heading', { name: 'Company Integrations' })).toBeInTheDocument();
    expect(screen.getByText('Acme GitHub')).toBeInTheDocument();
    expect(screen.getByText('Acme GitLab')).toBeInTheDocument();
    expect(screen.getAllByText(/Jane Doe/)).toHaveLength(2);
    expect(screen.getByText('2 integrations')).toBeInTheDocument();
  });

  // == Azure DevOps ==

  const azureIntegration = (overrides: Partial<Integration> = {}): Integration =>
    makeIntegration({
      id: 3,
      name: 'contoso/Customer Platform',
      provider: 'azure_devops',
      scopeIndicator: 'project',
      azureAuthMode: 'service_principal',
      azureOrganization: 'contoso',
      azureProjectName: 'Customer Platform',
      azureIdentity: 'Aixle',
      azureUrl: 'https://dev.azure.com/contoso',
      ...overrides,
    });

  const azureDevopsProps = {
    enabled: true,
    patModeEnabled: false,
    installations: [
      {
        id: 7,
        organizationSlug: 'contoso',
        tenantId: 't',
        status: 'active',
        projects: [{ id: 'p1', name: 'Customer Platform' }],
      },
    ],
  };

  it('offers Azure DevOps in a project only when the deployment enables it', async () => {
    const { rerender } = renderPage(
      <IntegrationsContent title="Integrations" basePath="/company/projects/1/integrations" integrations={[]} />,
      { props: settingsProps },
    );

    expect(screen.queryByRole('button', { name: 'Azure DevOps' })).not.toBeInTheDocument();

    rerender(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        azureDevops={azureDevopsProps}
      />,
    );

    expect(await screen.findByRole('button', { name: 'Azure DevOps' })).toBeInTheDocument();
  });

  it('shows every Azure project a connection covers, whose identity it acts as, and what agents may do', () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[
          azureIntegration({
            name: 'contoso (2 projects)',
            azureProjectIds: ['p1', 'p2'],
            azureProjectDisplayNames: ['Customer Platform', 'Payments'],
            azureCapabilities: ['repositories.read', 'pull_requests.write'],
          }),
        ]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('Azure DevOps')).toBeInTheDocument();
    expect(screen.getByText('contoso · as Aixle (service principal)')).toBeInTheDocument();
    const projects = screen.getByLabelText('Azure projects of contoso (2 projects)');
    expect(within(projects).getByText('Customer Platform')).toBeInTheDocument();
    expect(within(projects).getByText('Payments')).toBeInTheDocument();
    expect(screen.getByText('Agents may clone and push · open pull requests')).toBeInTheDocument();
  });

  it('opens the edit dialog of an Azure connection from its row', async () => {
    answerFetch({
      'GET /company/projects/1/integrations/3/azure_devops_projects': {
        projects: [{ id: 'p1', name: 'Customer Platform' }],
      },
    });
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[azureIntegration({ azureProjectIds: ['p1'], azureProjectDisplayNames: ['Customer Platform'] })]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Edit connection contoso/Customer Platform' }));

    const dialog = await screen.findByRole('dialog', { name: 'Edit Azure DevOps connection' });
    expect(await within(dialog).findByRole('checkbox', { name: 'Customer Platform' })).toBeChecked();
  });

  it("names the customer's own Entra app on a connection that runs on it", () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[azureIntegration({ azureIdentity: 'Your Entra app (4f1c2a7b…)' })]}
        azureDevops={{
          ...azureDevopsProps,
          connections: {
            '3': {
              credentialKind: 'federated',
              clientId: '4f1c2a7b-0000-4000-8000-000000000001',
              approvedBy: null,
              approvedAt: null,
              serviceHooks: [],
            },
          },
        }}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('contoso · as your own Entra app (4f1c2a7b…)')).toBeInTheDocument();
  });

  it('names the token owner rather than the application for a PAT connection', () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[azureIntegration({ azureAuthMode: 'pat', azureIdentity: null })]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText(/as Jane Doe \(token\)/)).toBeInTheDocument();
  });

  it('testing a connection posts to its test_connection action', async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[azureIntegration()]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: /Test connection for contoso/ }));

    await waitFor(() =>
      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/1/integrations/3/test_connection',
        {},
        expect.anything(),
      ),
    );
  });

  // == Jira ==

  const jiraIntegration = (overrides: Partial<Integration> = {}): Integration =>
    makeIntegration({
      id: 8,
      name: 'Jira · acme.atlassian.net',
      provider: 'jira',
      scopeIndicator: 'project',
      jiraAuthMode: 'service_account',
      jiraSiteUrl: 'https://acme.atlassian.net',
      jiraProjects: [
        { id: '10000', key: 'ENG', name: 'Engineering' },
        { id: '10001', key: 'OPS', name: 'Operations' },
      ],
      jiraIdentity: 'Aixle Bot',
      ...overrides,
    });

  it('offers Jira in a project, and says which projects a connection covers and as whom', () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[jiraIntegration()]}
        jira={{ oauthEnabled: true }}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('ENG, OPS · as Aixle Bot (service account)')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /Webhook setup for Jira/ })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Open Jira · acme.atlassian.net in Jira/ })).toHaveAttribute(
      'href',
      'https://acme.atlassian.net',
    );
  });

  it('opens the project picker for the connection the Atlassian app just made', async () => {
    vi.mocked(globalThis.fetch).mockResolvedValue({ ok: true, json: async () => ({ projects: [] }) } as Response);
    window.history.pushState({}, '', '/company/projects/1/integrations?jira_setup=8');
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[jiraIntegration({ status: 'inactive', jiraAuthMode: 'oauth', jiraProjects: [], jiraSites: [] })]}
        jira={{ oauthEnabled: true }}
      />,
      { props: settingsProps },
    );

    expect(await screen.findByRole('dialog', { name: 'Jira projects' })).toBeInTheDocument();
    expect(screen.getByText('Choose the Jira projects to finish connecting')).toBeInTheDocument();
    window.history.pushState({}, '', '/');
    vi.mocked(globalThis.fetch).mockReset();
  });

  // == Linear ==

  const linearIntegration = (overrides: Partial<Integration> = {}): Integration =>
    makeIntegration({
      id: 9,
      name: 'Linear · Acme',
      provider: 'linear',
      scopeIndicator: 'project',
      linearAuthMode: 'api_key',
      linearWorkspaceUrl: 'https://linear.app/acme',
      linearTeams: [
        { id: 't-eng', key: 'ENG', name: 'Engineering' },
        { id: 't-ops', key: 'OPS', name: 'Operations' },
      ],
      linearIdentity: 'Aixle Bot',
      ...overrides,
    });

  it('offers Linear in a project, and says which teams a connection covers, as whom and why events stall', async () => {
    const user = userEvent.setup();
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[
          linearIntegration({ linearWebhookError: "Only a Linear workspace admin's API key can register webhooks." }),
        ]}
        linear={{ oauthEnabled: false }}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('ENG, OPS · as Aixle Bot (API key)')).toBeInTheDocument();
    expect(screen.getByText("Only a Linear workspace admin's API key can register webhooks.")).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Open Linear · Acme in Linear/ })).toHaveAttribute(
      'href',
      'https://linear.app/acme',
    );
    expect(screen.getByRole('button', { name: /Test connection for Linear/ })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: /Connect/ }));
    await user.click(await screen.findByRole('menuitem', { name: 'Linear' }));
    expect(await screen.findByRole('dialog', { name: 'Connect Linear' })).toBeInTheDocument();
  });

  it('does not offer Linear outside a project', () => {
    renderPage(<IntegrationsContent title="Integrations" basePath="/company/integrations" integrations={[]} />, {
      props: settingsProps,
    });

    expect(screen.queryByRole('button', { name: 'Linear' })).not.toBeInTheDocument();
  });

  it('opens the team picker for the connection the Linear app just made', async () => {
    vi.mocked(globalThis.fetch).mockResolvedValue({ ok: true, json: async () => ({ teams: [] }) } as Response);
    window.history.pushState({}, '', '/company/projects/1/integrations?linear_setup=9');
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[linearIntegration({ status: 'inactive', linearAuthMode: 'oauth', linearTeams: [] })]}
        linear={{ oauthEnabled: true }}
      />,
      { props: settingsProps },
    );

    expect(await screen.findByRole('dialog', { name: 'Linear teams' })).toBeInTheDocument();
    expect(screen.getByText('Choose the Linear teams to finish connecting')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Test connection for Linear/ })).not.toBeInTheDocument();
    window.history.pushState({}, '', '/');
    vi.mocked(globalThis.fetch).mockReset();
  });

  // == YouTrack ==

  it('offers YouTrack in a project, and says which projects a connection covers, as whom and which have sent nothing', async () => {
    const user = userEvent.setup();
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[
          makeIntegration({
            id: 7,
            name: 'YouTrack · acme.youtrack.cloud',
            provider: 'youtrack',
            scopeIndicator: 'project',
            youtrackBaseUrl: 'https://acme.youtrack.cloud',
            youtrackProjects: [
              { id: '0-1', key: 'APP', name: 'Application' },
              { id: '0-2', key: 'OPS', name: 'Operations' },
            ],
            youtrackIdentity: 'aixle-flow',
            youtrackWebhooksPending: ['APP', 'OPS'],
          }),
        ]}
        youtrack={{ enabled: true, marketplaceUrl: 'https://plugins.jetbrains.com/plugin/aixle-flow' }}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('APP, OPS · as @aixle-flow')).toBeInTheDocument();
    expect(
      screen.getByText(
        'No event yet from APP, OPS — check that the Aixle Flow app is attached to those projects in YouTrack',
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Open YouTrack · acme.youtrack.cloud in YouTrack/ })).toHaveAttribute(
      'href',
      'https://acme.youtrack.cloud',
    );
    expect(screen.getByRole('link', { name: /Manage YouTrack · acme.youtrack.cloud in YouTrack/ })).toHaveAttribute(
      'href',
      'https://acme.youtrack.cloud/admin/app/aixle-flow/connect',
    );
    expect(screen.getByRole('button', { name: /Test connection for YouTrack/ })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Webhook setup for YouTrack/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /YouTrack projects for/ })).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: /Connect/ }));
    await user.click(await screen.findByRole('menuitem', { name: 'YouTrack' }));
    expect(await screen.findByRole('dialog', { name: 'Connect YouTrack' })).toBeInTheDocument();
  });

  // == GitHub Projects ==

  it('lists the GitHub projects a connection covers and opens their picker from the row', async () => {
    const user = userEvent.setup();
    vi.mocked(globalThis.fetch).mockResolvedValue({
      ok: true,
      json: async () => ({ projects: [], selected: [] }),
    } as Response);
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[
          makeIntegration({
            scopeIndicator: 'project',
            githubAuthMode: 'app',
            githubProjectsSupported: true,
            githubProjects: [
              { id: 'PVT_1', number: 5, title: 'Roadmap', url: 'https://github.com/orgs/acme/projects/5' },
            ],
          }),
        ]}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('projects: Roadmap')).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'GitHub Projects for Acme GitHub' }));
    expect(await screen.findByRole('dialog', { name: 'GitHub Projects' })).toBeInTheDocument();
    vi.mocked(globalThis.fetch).mockReset();
  });

  it('offers no GitHub Projects on a connection that cannot carry them', () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[makeIntegration({ scopeIndicator: 'project', githubAuthMode: 'pat' })]}
      />,
      { props: settingsProps },
    );

    expect(screen.queryByRole('button', { name: /GitHub Projects for/ })).not.toBeInTheDocument();
  });

  it('reopens the Azure dialog where the Microsoft sign-in left off', async () => {
    vi.mocked(globalThis.fetch).mockResolvedValue({
      ok: true,
      json: async () => ({
        organization: 'contoso',
        tenantId: 't',
        identity: 'grace@contoso.com',
        alreadyBound: false,
        projects: [],
      }),
    } as Response);
    window.history.pushState({}, '', '/company/projects/1/integrations?azure_setup=held-1&azure_organization=contoso');
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    expect(await screen.findByText(/Verified as grace@contoso.com/)).toBeInTheDocument();
    expect(window.location.search).toBe('');
    window.history.pushState({}, '', '/');
    vi.mocked(globalThis.fetch).mockReset();
  });

  it('reopens the edit dialog of the connection that went to approve more projects', async () => {
    const fetchSpy = answerFetch({
      'GET /company/projects/1/integrations/3/azure_devops_projects': {
        projects: [{ id: 'p1', name: 'Customer Platform' }],
      },
      'POST /company/projects/1/integrations/azure_devops_inspect': {
        organization: 'contoso',
        tenantId: 't',
        identity: 'grace@contoso.com',
        alreadyBound: true,
        projects: [
          { id: 'p1', name: 'Customer Platform' },
          { id: 'p2', name: 'Payments' },
        ],
      },
    });
    window.history.pushState(
      {},
      '',
      '/company/projects/1/integrations?azure_setup=held-1&azure_organization=contoso&azure_integration=3',
    );
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[azureIntegration({ azureProjectIds: ['p1'], azureProjectDisplayNames: ['Customer Platform'] })]}
        azureDevops={azureDevopsProps}
      />,
      { props: settingsProps },
    );

    const dialog = await screen.findByRole('dialog', { name: 'Edit Azure DevOps connection' });
    expect(await within(dialog).findByRole('checkbox', { name: /Payments/ })).not.toBeChecked();
    expect(within(dialog).getByText('Needs approval')).toBeInTheDocument();
    const inspect = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/azure_devops_inspect'));
    expect(JSON.parse(String(inspect?.[1]?.body))).toEqual({ organization: 'contoso', sign_in: 'held-1' });
    expect(window.location.search).toBe('');
    window.history.pushState({}, '', '/');
  });

  describe('Aixle Insights', () => {
    const insights: InsightsProps = {
      enabled: true,
      connection: { status: 'active', organizationName: 'Acme', connectedAt: '2026-11-11T10:00:00Z' },
      project: { export: true, insightsProjectId: null },
      canConnect: true,
      canManage: true,
      delivery: { pending: 3, oldestPendingAt: null, failed: 0, lastError: null },
    };
    const insightsRow = makeIntegration({ id: 5, name: 'Aixle Insights — Acme', provider: 'insights' });
    const renderInsights = (props: { integrations: Integration[]; insights: InsightsProps }) =>
      renderPage(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/3/integrations"
          projectId={3}
          integrations={props.integrations}
          insights={props.insights}
        />,
        { props: settingsProps },
      );

    it('is offered under Connect until the company is connected', async () => {
      const user = userEvent.setup();
      renderInsights({ integrations: [], insights: { ...insights, connection: null } });

      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      await user.click(await screen.findByRole('menuitem', { name: 'Aixle Insights' }));

      expect(await screen.findByRole('dialog', { name: 'Connect Aixle Insights' })).toBeInTheDocument();
    });

    it("is a company-wide row, with this project's dialog and its own rotate and disconnect", async () => {
      const user = userEvent.setup();
      renderInsights({ integrations: [insightsRow], insights });

      const row = screen.getByRole('row', { name: /Aixle Insights — Acme/ });
      expect(within(row).getByText('This project: sent · 3 waiting')).toBeInTheDocument();
      expect(within(row).queryByRole('button', { name: 'Remove' })).not.toBeInTheDocument();

      await user.click(within(row).getByRole('button', { name: 'Rotate the Insights secret' }));
      expect(router.post).toHaveBeenCalledWith('/company/projects/3/insights/rotate', {}, { preserveScroll: true });

      await user.click(within(row).getByRole('button', { name: 'Aixle Insights for this project' }));
      expect(await screen.findByRole('dialog', { name: 'Aixle Insights for this project' })).toBeInTheDocument();
    });

    it('asks before disconnecting, and the disconnect revokes it at Insights', async () => {
      const user = userEvent.setup();
      renderInsights({ integrations: [insightsRow], insights });

      await user.click(screen.getByRole('button', { name: 'Disconnect Aixle Insights' }));
      const confirm = await screen.findByRole('dialog', { name: 'Disconnect Aixle Insights' });
      await user.click(within(confirm).getByRole('button', { name: 'Disconnect' }));

      expect(router.delete).toHaveBeenCalledWith('/company/projects/3/insights/disconnect', { preserveScroll: true });
    });

    it('asks for a new code once Insights refused the connection', () => {
      renderInsights({
        integrations: [{ ...insightsRow, status: 'error' }],
        insights: { ...insights, connection: { ...insights.connection!, status: 'error' } },
      });

      expect(screen.getByRole('button', { name: 'Enter a new Insights pairing code' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Rotate the Insights secret' })).not.toBeInTheDocument();
    });

    it('leaves the connection to a company admin', () => {
      renderInsights({ integrations: [insightsRow], insights: { ...insights, canConnect: false } });

      expect(screen.getByRole('button', { name: 'Aixle Insights for this project' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Rotate the Insights secret' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Disconnect Aixle Insights' })).not.toBeInTheDocument();
    });
  });

  describe('AWS', () => {
    const awsOidcRow = makeIntegration({ id: 9, name: 'AWS', provider: 'aws_oidc', scopeIndicator: 'project' });
    const renderAwsOidc = (props: { integrations: Integration[]; awsOidc: AwsOidcProps }) =>
      renderPage(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/3/integrations"
          projectId={3}
          integrations={props.integrations}
          awsOidc={props.awsOidc}
        />,
        { props: settingsProps },
      );

    it('is offered under Connect only to someone who can manage it, and connecting opens it', async () => {
      const user = userEvent.setup();
      const { unmount } = renderAwsOidc({
        integrations: [],
        awsOidc: buildAwsOidcProps({ canManage: false, connection: null }),
      });

      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'AWS (OIDC)' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'AWS (OIDC)' })).not.toBeInTheDocument();
      unmount();

      const { rerender } = renderAwsOidc({ integrations: [], awsOidc: buildAwsOidcProps({ connection: null }) });
      expect(screen.getByRole('button', { name: 'AWS (OIDC)' })).toBeInTheDocument();
      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      await user.click(await screen.findByRole('menuitem', { name: 'AWS (OIDC)' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/3/aws_oidc/connect',
        {},
        expect.objectContaining({ preserveScroll: true }),
      );
      // The redirect back brings the new connection; the visit's onSuccess then opens it.
      rerender(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/3/integrations"
          projectId={3}
          integrations={[awsOidcRow]}
          awsOidc={buildAwsOidcProps()}
        />,
      );
      const options = vi.mocked(router.post).mock.lastCall?.[2] as { onSuccess?: () => void };
      act(() => options.onSuccess?.());
      expect(await screen.findByRole('dialog', { name: 'AWS (OIDC)' })).toBeInTheDocument();
    });

    it('is not offered to someone who cannot manage it', async () => {
      const user = userEvent.setup();
      renderAwsOidc({ integrations: [], awsOidc: buildAwsOidcProps({ canManage: false, connection: null }) });

      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'AWS (OIDC)' })).not.toBeInTheDocument();
    });

    it('is a row with the issuer and role count, managed from its dialog', async () => {
      const user = userEvent.setup();
      renderAwsOidc({ integrations: [awsOidcRow], awsOidc: buildAwsOidcProps() });

      const row = screen.getByRole('row', { name: /^AWS/ });
      expect(within(row).getByText('flow.example.com/oidc/9fK2abc · 1 role')).toBeInTheDocument();
      await user.click(within(row).getByRole('button', { name: 'Manage AWS (OIDC)' }));

      expect(await screen.findByRole('dialog', { name: 'AWS (OIDC)' })).toBeInTheDocument();
    });

    it('asks before disconnecting', async () => {
      const user = userEvent.setup();
      renderAwsOidc({ integrations: [awsOidcRow], awsOidc: buildAwsOidcProps() });

      await user.click(screen.getByRole('button', { name: 'Disconnect AWS (OIDC)' }));
      const confirm = await screen.findByRole('dialog', { name: 'Disconnect AWS (OIDC)' });
      await user.click(within(confirm).getByRole('button', { name: 'Disconnect' }));

      expect(router.delete).toHaveBeenCalledWith('/company/projects/3/aws_oidc/disconnect', { preserveScroll: true });
    });

    it('offers Reconnect once disconnected', async () => {
      const user = userEvent.setup();
      renderAwsOidc({
        integrations: [{ ...awsOidcRow, status: 'inactive' }],
        awsOidc: buildAwsOidcProps({ connection: buildAwsOidcConnection({ status: 'inactive' }) }),
      });

      expect(screen.getByText(/Disconnected: AWS refuses its tokens/)).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Disconnect AWS (OIDC)' })).not.toBeInTheDocument();
      await user.click(screen.getByRole('button', { name: 'Reconnect AWS (OIDC)' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/3/aws_oidc/connect',
        {},
        expect.objectContaining({ preserveScroll: true }),
      );
    });
  });

  describe('Google Workspace & Cloud', () => {
    const googleRow = makeIntegration({
      id: 10,
      name: 'Google Workspace & Cloud',
      provider: 'google',
      scopeIndicator: 'project',
    });
    const renderGoogle = (props: { integrations: Integration[]; google: GoogleProps }) =>
      renderPage(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/3/integrations"
          projectId={3}
          integrations={props.integrations}
          google={props.google}
        />,
        { props: settingsProps },
      );

    it('is offered under Connect only to someone who can manage it, and connecting opens it', async () => {
      const user = userEvent.setup();
      const { unmount } = renderGoogle({
        integrations: [],
        google: buildGoogleProps({ canManage: false, connection: null }),
      });

      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'Google Workspace & Cloud' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Google Workspace & Cloud' })).not.toBeInTheDocument();
      unmount();

      const { rerender } = renderGoogle({ integrations: [], google: buildGoogleProps({ connection: null }) });
      expect(screen.getByRole('button', { name: 'Google Workspace & Cloud' })).toBeInTheDocument();
      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      await user.click(await screen.findByRole('menuitem', { name: 'Google Workspace & Cloud' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/3/google/connect',
        {},
        expect.objectContaining({ preserveScroll: true }),
      );
      // The redirect back brings the new connection; the visit's onSuccess then opens it.
      rerender(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/3/integrations"
          projectId={3}
          integrations={[googleRow]}
          google={buildGoogleProps()}
        />,
      );
      const options = vi.mocked(router.post).mock.lastCall?.[2] as { onSuccess?: () => void };
      act(() => options.onSuccess?.());
      expect(await screen.findByRole('dialog', { name: 'Google Workspace & Cloud' })).toBeInTheDocument();
    });

    it('is not offered to someone who cannot manage it', async () => {
      const user = userEvent.setup();
      renderGoogle({ integrations: [], google: buildGoogleProps({ canManage: false, connection: null }) });

      await user.click(screen.getAllByRole('button', { name: /Connect/ })[0]);
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'Google Workspace & Cloud' })).not.toBeInTheDocument();
    });

    it('is a row with the issuer and role count, managed from its dialog', async () => {
      const user = userEvent.setup();
      renderGoogle({ integrations: [googleRow], google: buildGoogleProps() });

      const row = screen.getByRole('row', { name: /^Google Workspace & Cloud/ });
      expect(within(row).getByText('flow.example.com/oidc/9fK2abc · 1 role')).toBeInTheDocument();
      await user.click(within(row).getByRole('button', { name: 'Manage Google Workspace & Cloud' }));

      expect(await screen.findByRole('dialog', { name: 'Google Workspace & Cloud' })).toBeInTheDocument();
    });

    it('asks before disconnecting', async () => {
      const user = userEvent.setup();
      renderGoogle({ integrations: [googleRow], google: buildGoogleProps() });

      await user.click(screen.getByRole('button', { name: 'Disconnect Google Workspace & Cloud' }));
      const confirm = await screen.findByRole('dialog', { name: 'Disconnect Google Workspace & Cloud' });
      await user.click(within(confirm).getByRole('button', { name: 'Disconnect' }));

      expect(router.delete).toHaveBeenCalledWith('/company/projects/3/google/disconnect', { preserveScroll: true });
    });

    it('offers Reconnect once disconnected', async () => {
      const user = userEvent.setup();
      renderGoogle({
        integrations: [{ ...googleRow, status: 'inactive' }],
        google: buildGoogleProps({ connection: buildGoogleConnection({ status: 'inactive' }) }),
      });

      expect(screen.getByText(/Disconnected: Google refuses its tokens/)).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Disconnect Google Workspace & Cloud' })).not.toBeInTheDocument();
      await user.click(screen.getByRole('button', { name: 'Reconnect Google Workspace & Cloud' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/3/google/connect',
        {},
        expect.objectContaining({ preserveScroll: true }),
      );
    });
  });

  it('shows the empty state when there are no integrations', () => {
    renderPage(
      <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
      { props: settingsProps },
    );

    expect(screen.getByText('No integrations connected')).toBeInTheDocument();
    // The empty-state action buttons are labeled by provider name only ("GitHub", "GitLab", ...).
    expect(screen.getByRole('button', { name: 'GitHub' })).toBeInTheDocument();
  });

  it('connecting GitLab with a valid token fires a router.post with the gitlab payload', async () => {
    renderPage(
      <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));

    const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
    await userEvent.type(within(dialog).getByPlaceholderText('glpat-...'), 'glpat-secret-token');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/integrations',
      expect.objectContaining({ provider: 'gitlab', personalAccessToken: 'glpat-secret-token' }),
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('offers signing in with GitLab first where the deployment has the OAuth app', async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        gitlab={{ oauthEnabled: true }}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
    const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });

    expect(within(dialog).getByRole('link', { name: 'Sign in with GitLab' })).toHaveAttribute(
      'href',
      '/company/projects/1/integrations/gitlab_oauth_start',
    );
    expect(within(dialog).getByPlaceholderText('glpat-...')).toBeInTheDocument();
  });

  it('keeps the GitLab dialog open with the reason when GitLab refuses the token', async () => {
    renderPage(
      <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
    const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
    await userEvent.type(within(dialog).getByPlaceholderText('glpat-...'), 'glpat-expired');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

    const options = vi.mocked(router.post).mock.lastCall?.[2] as
      { onError?: (errors: Record<string, string>) => void } | undefined;
    act(() => options?.onError?.({ personalAccessToken: 'GitLab rejected this token.' }));

    expect(within(dialog).getByText('GitLab rejected this token.')).toBeInTheDocument();
    expect(screen.getByRole('dialog', { name: /Connect GitLab/i })).toBeInTheDocument();
  });

  it('keeps the GitLab Connect button disabled until a token is entered', async () => {
    renderPage(
      <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));

    const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
    expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeDisabled();
    expect(router.post).not.toHaveBeenCalled();
  });

  it('removing an integration confirms and then fires router.delete to the right path', async () => {
    renderPage(
      <IntegrationsContent
        title="Company Integrations"
        basePath="/company/integrations"
        integrations={[makeIntegration({ id: 7, name: 'Acme GitHub' })]}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: /Remove/i }));

    // Mantine's openConfirmModal renders a confirmation dialog with a "Remove" confirm button.
    const confirmDialog = await screen.findByRole('dialog', { name: /Remove Integration/i });
    await userEvent.click(within(confirmDialog).getByRole('button', { name: 'Remove' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith(
        '/company/integrations/7',
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  describe('after a remove', () => {
    type DeleteOptions = { onSuccess?: (page: { props: Record<string, unknown> }) => void };

    // Mantine's notification store outlives a test: a toast of the one before must not reach the next.
    beforeEach(() => notifications.clean());
    afterEach(() => notifications.clean());

    async function confirmRemove(): Promise<DeleteOptions | undefined> {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[makeIntegration({ id: 7, name: 'Acme Coder' })]}
        />,
        { props: settingsProps },
      );
      await userEvent.click(screen.getByRole('button', { name: /Remove/i }));
      const confirmDialog = await screen.findByRole('dialog', { name: /Remove Integration/i });
      await userEvent.click(within(confirmDialog).getByRole('button', { name: 'Remove' }));
      await waitFor(() => expect(router.delete).toHaveBeenCalled());
      return vi.mocked(router.delete).mock.lastCall?.[1] as DeleteOptions | undefined;
    }

    it('shows the success toast once the integration is removed', async () => {
      const options = await confirmRemove();
      act(() => options?.onSuccess?.({ props: { flash: { notice: 'Integration removed' } } }));

      expect(await screen.findByText('Integration removed')).toBeInTheDocument();
    });

    it('shows no success toast when the removal is refused', async () => {
      const options = await confirmRemove();
      act(() => options?.onSuccess?.({ props: { flash: { alert: 'Integration is used by runners: r2, r2b' } } }));

      expect(screen.queryByText('Integration removed')).not.toBeInTheDocument();
    });
  });

  describe('GitHub connect navigation', () => {
    // window.location is read-only in jsdom; swap it for a plain object so we can
    // observe handleConnectGithub's assignment to location.href.
    const originalLocation = window.location;

    beforeEach(() => {
      Object.defineProperty(window, 'location', {
        configurable: true,
        writable: true,
        value: { href: '' },
      });
    });

    afterEach(() => {
      Object.defineProperty(window, 'location', {
        configurable: true,
        writable: true,
        value: originalLocation,
      });
    });

    // Connecting GitHub opens the mode dialog first — GitHub App or a personal
    // access token. The App path then navigates to the SERVER endpoint, which
    // mints a signed state (Oauth::State) and redirects to GitHub; the state is
    // no longer built client-side (§7).
    it('connecting GitHub from the empty state opens the dialog and installs the app', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'GitHub' }));
      await userEvent.click(await screen.findByRole('button', { name: 'Continue to GitHub' }));

      expect(window.location.href).toBe('/company/integrations/github_app_install');
    });

    it('in a project context it navigates to that project’s install endpoint', async () => {
      renderPage(
        <IntegrationsContent title="Project Integrations" basePath="/projects/42/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'GitHub' }));
      await userEvent.click(await screen.findByRole('button', { name: 'Continue to GitHub' }));

      expect(window.location.href).toBe('/projects/42/integrations/github_app_install');
    });

    it('opens the dialog from the Connect menu when integrations already exist', async () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[makeIntegration({ id: 1, name: 'Existing GitHub' })]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
      await userEvent.click(await screen.findByRole('menuitem', { name: 'GitHub' }));
      await userEvent.click(await screen.findByRole('button', { name: 'Continue to GitHub' }));

      expect(window.location.href).toBe('/company/integrations/github_app_install');
    });
  });

  // A token connection acts as a person and receives no webhooks, so the row
  // has to say so — the two facts someone debugging a stalled gate needs.
  it('marks a GitHub connection that runs on a personal access token', () => {
    renderPage(
      <IntegrationsContent
        title="Project Integrations"
        basePath="/projects/42/integrations"
        integrations={[makeIntegration({ id: 4, name: 'octodev', githubAuthMode: 'pat', githubTokenScopes: ['repo'] })]}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('token · as Jane Doe · repo')).toBeInTheDocument();
  });

  it('does not mark an App-backed GitHub connection as a token one', () => {
    renderPage(
      <IntegrationsContent
        title="Project Integrations"
        basePath="/projects/42/integrations"
        integrations={[makeIntegration({ id: 5, name: 'acme', githubAuthMode: 'app' })]}
      />,
      { props: settingsProps },
    );

    expect(screen.queryByText(/^token · /)).not.toBeInTheDocument();
  });

  it('renders the status badge text and color for a non-active integration', () => {
    renderPage(
      <IntegrationsContent
        title="Company Integrations"
        basePath="/company/integrations"
        integrations={[makeIntegration({ id: 9, name: 'Broken GitHub', status: 'error' })]}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText('Error')).toBeInTheDocument();
  });

  it('tests a GitHub connection from its row', async () => {
    renderPage(
      <IntegrationsContent
        title="Project Integrations"
        basePath="/projects/42/integrations"
        integrations={[makeIntegration({ id: 5, name: 'acme', githubAuthMode: 'app', scopeIndicator: 'project' })]}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Test connection for acme' }));

    await waitFor(() =>
      expect(router.post).toHaveBeenCalledWith('/projects/42/integrations/5/test_connection', {}, expect.anything()),
    );
  });

  // An uninstall on GitHub has to read as one, not as a bare "Error".
  it('says why a GitHub connection is not working', () => {
    renderPage(
      <IntegrationsContent
        title="Project Integrations"
        basePath="/projects/42/integrations"
        integrations={[
          makeIntegration({
            id: 5,
            name: 'acme',
            status: 'error',
            githubAuthMode: 'app',
            scopeIndicator: 'project',
            githubError: 'The GitHub App was uninstalled on GitHub. Install it again, or remove this connection.',
          }),
        ]}
      />,
      { props: settingsProps },
    );

    expect(screen.getByText(/The GitHub App was uninstalled on GitHub/)).toBeInTheDocument();
  });

  it('warns that removing an App connection leaves the app installed on GitHub', async () => {
    renderPage(
      <IntegrationsContent
        title="Project Integrations"
        basePath="/projects/42/integrations"
        integrations={[
          makeIntegration({
            id: 5,
            name: 'acme',
            githubAuthMode: 'app',
            scopeIndicator: 'project',
            githubUrl: 'https://github.com/apps/aixle-app/installations/55',
          }),
        ]}
      />,
      { props: settingsProps },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Remove' }));

    const dialog = await screen.findByRole('dialog', { name: /Remove Integration/i });
    expect(within(dialog).getByText(/stays installed on GitHub/)).toBeInTheDocument();
    expect(within(dialog).getByRole('link', { name: 'Uninstall it on GitHub' })).toHaveAttribute(
      'href',
      'https://github.com/apps/aixle-app/installations/55',
    );
  });

  it('renders a Settings link to the github management URL when present', () => {
    renderPage(
      <IntegrationsContent
        title="Company Integrations"
        basePath="/company/integrations"
        integrations={[
          makeIntegration({ id: 3, name: 'Linked GitHub', githubUrl: 'https://github.com/settings/installations/55' }),
        ]}
      />,
      { props: settingsProps },
    );

    const settingsLink = screen.getByRole('link', { name: /Settings/i });
    expect(settingsLink).toHaveAttribute('href', 'https://github.com/settings/installations/55');
    expect(settingsLink).toHaveAttribute('target', '_blank');
  });

  describe('project context scope filter', () => {
    it('shows both project- and company-scoped integrations by default, with a scope badge', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[
            makeIntegration({ id: 1, name: 'Project Scoped', scopeIndicator: 'project' }),
            makeIntegration({ id: 2, name: 'Org Wide', scopeIndicator: 'company' }),
          ]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('Project Scoped')).toBeInTheDocument();
      expect(screen.getByText('Org Wide')).toBeInTheDocument();
      expect(screen.getByText('company')).toBeInTheDocument();
      expect(screen.getByText('project')).toBeInTheDocument();
    });

    it('filtering to Project scope hides company-wide integrations and their Remove action stays hidden either way', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[makeIntegration({ id: 2, name: 'Org Wide', scopeIndicator: 'company' })]}
        />,
        { props: settingsProps },
      );

      // Company-scoped integrations in a project context are read-only: no Remove action.
      expect(screen.queryByRole('button', { name: /Remove/i })).not.toBeInTheDocument();

      await userEvent.click(screen.getByRole('radio', { name: 'Project' }));

      expect(screen.queryByText('Org Wide')).not.toBeInTheDocument();
      expect(screen.getByText('No integrations in this scope.')).toBeInTheDocument();
    });
  });

  describe('Coder connect modal', () => {
    // The templates the typed token can see, and a prefix made from the project's name.
    beforeEach(() => {
      answerFetch({
        'POST /company/integrations/coder_templates': {
          templates: ['aws-template', 'other-template'],
          suggestedPrefix: 'acme',
        },
      });
    });

    const openCoderModal = async () => {
      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
      await userEvent.click(await screen.findByRole('menuitem', { name: 'Coder' }));
      return screen.findByRole('dialog', { name: /Connect Coder/i });
    };

    const fillAndLoadTemplates = async (dialog: HTMLElement, url: string) => {
      await userEvent.type(within(dialog).getByPlaceholderText('https://coder.example.com'), url);
      await userEvent.type(within(dialog).getByPlaceholderText('vFVrbTLdls-...'), 'session-token-xyz');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Load templates' }));
      await waitFor(() => expect(within(dialog).getByLabelText(/Machine name prefix/)).toHaveValue('acme'));
    };

    it('asks browsers and password managers not to fill the URL and token', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      const url = within(dialog).getByPlaceholderText('https://coder.example.com');
      const token = within(dialog).getByPlaceholderText('vFVrbTLdls-...');

      expect(url).toHaveAttribute('autocomplete', 'off');
      expect(token).toHaveAttribute('autocomplete', 'new-password');
      for (const input of [url, token]) {
        expect(input.getAttribute('name')).toBeTruthy();
        expect(input.getAttribute('name')).not.toMatch(/user|login|email|pass(word)?\b/i);
      }
    });

    it('keeps Connect disabled and shows a validation error for a non-http(s) URL', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.type(
        within(dialog).getByPlaceholderText('https://coder.example.com'),
        'ftp://insecure.example.com',
      );
      await userEvent.type(within(dialog).getByPlaceholderText('vFVrbTLdls-...'), 'tok-123');

      expect(within(dialog).getByText('Must be a valid http or https URL')).toBeInTheDocument();
      expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeDisabled();
      expect(router.post).not.toHaveBeenCalled();
    });

    it('allows an http coder URL', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await fillAndLoadTemplates(dialog, 'http://coder.acme.dev');

      await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/integrations',
        expect.objectContaining({
          provider: 'coder',
          coderUrl: 'http://coder.acme.dev',
          sessionToken: 'session-token-xyz',
          defaultTemplate: 'aws-template',
          machinePrefix: 'acme',
        }),
        expect.any(Object),
      );
    });

    it('needs a template and a prefix: Connect stays disabled until the templates are loaded', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.type(within(dialog).getByPlaceholderText('https://coder.example.com'), 'https://coder.acme.dev');
      await userEvent.type(within(dialog).getByPlaceholderText('vFVrbTLdls-...'), 'session-token-xyz');

      expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeDisabled();
      expect(within(dialog).getByRole('combobox', { name: /Default template/ })).toBeDisabled();

      await userEvent.click(within(dialog).getByRole('button', { name: 'Load templates' }));
      await waitFor(() => expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeEnabled());
    });

    it('posts the chosen template and the edited prefix with the URL and token', async () => {
      const fetchSpy = answerFetch({
        'POST /company/integrations/coder_templates': {
          templates: ['aws-template', 'other-template'],
          suggestedPrefix: 'acme',
        },
      });
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await fillAndLoadTemplates(dialog, 'https://coder.acme.dev');
      await userEvent.click(within(dialog).getByRole('combobox', { name: /Default template/ }));
      await userEvent.click(await screen.findByRole('option', { name: 'other-template' }));
      const prefix = within(dialog).getByLabelText(/Machine name prefix/);
      await userEvent.clear(prefix);
      await userEvent.type(prefix, 'acme-prefix');

      await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

      expect(JSON.parse(fetchSpy.mock.calls[0][1]?.body as string)).toEqual({
        coder_url: 'https://coder.acme.dev',
        session_token: 'session-token-xyz',
      });
      expect(router.post).toHaveBeenCalledWith(
        '/company/integrations',
        expect.objectContaining({
          provider: 'coder',
          coderUrl: 'https://coder.acme.dev',
          sessionToken: 'session-token-xyz',
          defaultTemplate: 'other-template',
          machinePrefix: 'acme-prefix',
        }),
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('toggling Advanced reveals and hides the lock TTL', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      expect(within(dialog).queryByLabelText('Lock TTL (minutes)')).not.toBeInTheDocument();

      await userEvent.click(within(dialog).getByText('Advanced'));
      expect(within(dialog).getByLabelText('Lock TTL (minutes)')).toBeInTheDocument();

      await userEvent.click(within(dialog).getByText('Advanced'));
      expect(within(dialog).queryByLabelText('Lock TTL (minutes)')).not.toBeInTheDocument();
    });

    it('keeps Connect disabled when only the URL is filled but the token is empty', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.type(within(dialog).getByPlaceholderText('https://coder.example.com'), 'https://coder.acme.dev');

      // A valid URL alone is not enough — the session token is still required.
      expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeDisabled();
      expect(router.post).not.toHaveBeenCalled();
    });

    it('cancelling the Coder modal asks first, then closes it and clears the entered fields', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.type(within(dialog).getByPlaceholderText('https://coder.example.com'), 'https://coder.acme.dev');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
      expect(screen.getByRole('dialog', { name: /Connect Coder/i })).toBeInTheDocument();
      await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Connect Coder/i })).not.toBeInTheDocument());
      expect(router.post).not.toHaveBeenCalled();

      // Reopening yields a pristine form: closeCoderModal ran resetCoderForm on cancel.
      const reopened = await openCoderModal();
      expect(within(reopened).getByPlaceholderText('https://coder.example.com')).toHaveValue('');
    });

    it('closes an untouched Coder modal without asking, even with Advanced opened', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.click(within(dialog).getByText('Advanced'));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Clear' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Connect Coder/i })).not.toBeInTheDocument());
      expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
    });

    it('treats a changed lock TTL as unsaved input', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await userEvent.click(within(dialog).getByText('Advanced'));
      await userEvent.type(within(dialog).getByLabelText('Lock TTL (minutes)'), '0');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      expect(await screen.findByRole('dialog', { name: 'Discard unsaved changes?' })).toBeInTheDocument();
      expect(screen.getByRole('dialog', { name: /Connect Coder/i })).toBeInTheDocument();
    });

    it('surfaces the server error message in the dialog when the Coder connect fails', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      const dialog = await openCoderModal();
      await fillAndLoadTemplates(dialog, 'https://coder.acme.dev');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

      // The router mock records the call but never runs the callbacks itself; drive the onError
      // branch by invoking the captured callback, then assert the error is rendered in the dialog.
      const options = vi.mocked(router.post).mock.lastCall?.[2] as
        { onError?: (errors: Record<string, string>) => void } | undefined;
      act(() => options?.onError?.({ sessionToken: 'Token was rejected by Coder' }));

      expect(within(dialog).getByText('Token was rejected by Coder')).toBeInTheDocument();
      // The dialog stays open on failure so the user can correct the input.
      expect(screen.getByRole('dialog', { name: /Connect Coder/i })).toBeInTheDocument();
    });
  });

  describe('GitLab connect modal interactions', () => {
    it('cancelling the GitLab modal closes it without posting', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
      const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Connect GitLab/i })).not.toBeInTheDocument());
      expect(router.post).not.toHaveBeenCalled();
    });

    it('asks before closing over a typed token, then closes and clears it on Discard', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
      const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
      await userEvent.type(within(dialog).getByPlaceholderText('glpat-...'), 'glpat-draft');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Clear' }));

      const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
      expect(screen.getByRole('dialog', { name: /Connect GitLab/i })).toBeInTheDocument();
      await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Connect GitLab/i })).not.toBeInTheDocument());
      await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
      const reopened = await screen.findByRole('dialog', { name: /Connect GitLab/i });
      expect(within(reopened).getByPlaceholderText('glpat-...')).toHaveValue('');
    });

    it('pressing Enter in the token field submits the GitLab connection', async () => {
      renderPage(
        <IntegrationsContent title="Company Integrations" basePath="/company/integrations" integrations={[]} />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'GitLab' }));
      const dialog = await screen.findByRole('dialog', { name: /Connect GitLab/i });
      // Typing the token then Enter exercises the onKeyDown submit path (no button click).
      await userEvent.type(within(dialog).getByPlaceholderText('glpat-...'), 'glpat-enter-token{Enter}');

      expect(router.post).toHaveBeenCalledWith(
        '/company/integrations',
        expect.objectContaining({ provider: 'gitlab', personalAccessToken: 'glpat-enter-token' }),
        expect.objectContaining({ preserveScroll: true }),
      );
    });
  });

  describe('Slack connect navigation', () => {
    // Same window.location swap as the GitHub block: jsdom's location is read-only, so replace it
    // with a plain object to observe handleConnectSlack's assignment to location.href.
    const originalLocation = window.location;

    beforeEach(() => {
      Object.defineProperty(window, 'location', {
        configurable: true,
        writable: true,
        value: { href: '' },
      });
    });

    afterEach(() => {
      Object.defineProperty(window, 'location', {
        configurable: true,
        writable: true,
        value: originalLocation,
      });
    });

    const adminProps = {
      ...settingsProps,
      projectPermissions: { canExecute: true, canManage: true, canManageCompany: true },
    };

    it('connects Slack from the empty state for the whole company by default when a company admin asks', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[]}
          slack={{ enabled: true }}
        />,
        { props: adminProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Slack' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Slack' });
      expect(within(dialog).getByRole('radio', { name: 'Every project in the company' })).toBeChecked();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

      expect(window.location.href).toBe('/projects/42/integrations/slack_oauth_start?scope=company');
    });

    it('lets a company admin connect Slack for this project only', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[makeIntegration({ id: 1, name: 'Existing GitHub', scopeIndicator: 'project' })]}
          slack={{ enabled: true }}
        />,
        { props: adminProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
      await userEvent.click(await screen.findByRole('menuitem', { name: /Slack/i }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Slack' });
      await userEvent.click(within(dialog).getByRole('radio', { name: 'Only this project' }));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

      expect(window.location.href).toBe('/projects/42/integrations/slack_oauth_start?scope=project');
    });

    it('connects Slack for this project only when the member is not a company admin', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[]}
          slack={{ enabled: true }}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Slack' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Slack' });
      expect(within(dialog).getByRole('radio', { name: 'Every project in the company' })).toBeDisabled();
      expect(
        within(dialog).getByText('Only a company admin can connect it for the whole company.'),
      ).toBeInTheDocument();
      expect(within(dialog).getByRole('radio', { name: 'Only this project' })).toBeChecked();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

      expect(window.location.href).toBe('/projects/42/integrations/slack_oauth_start?scope=project');
    });

    it('leaves the page alone when the dialog is cancelled', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[]}
          slack={{ enabled: true }}
        />,
        { props: adminProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Slack' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Slack' });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
      expect(window.location.href).toBe('');
    });

    it('does not offer Slack on a deployment with no Slack app', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[]}
          slack={{ enabled: false }}
        />,
        { props: settingsProps },
      );

      expect(screen.getByRole('button', { name: 'GitLab' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Slack' })).not.toBeInTheDocument();
    });

    it('does not offer Slack in a company (non-project) context', async () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[makeIntegration({ id: 1, name: 'Existing GitHub' })]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));

      // GitHub/GitLab/Coder are offered, but Slack is project-scoped only.
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: /Slack/i })).not.toBeInTheDocument();
    });
  });

  describe('viewer without execute permission', () => {
    const readOnlyProps = { ...settingsProps, projectPermissions: { canExecute: false, canManage: false } };

    it('hides every connect action on the empty state', () => {
      renderPage(
        <IntegrationsContent title="Project Integrations" basePath="/projects/42/integrations" integrations={[]} />,
        { props: readOnlyProps },
      );

      expect(screen.getByText('No integrations connected')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Connect' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'GitHub' })).not.toBeInTheDocument();
    });

    it('hides the Remove action on integration rows', () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[makeIntegration({ id: 5, name: 'Acme GitHub' })]}
        />,
        { props: readOnlyProps },
      );

      // The row still renders, but its mutating controls are gone for a read-only viewer.
      expect(screen.getByText('Acme GitHub')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /Remove/i })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Connect' })).not.toBeInTheDocument();
    });
  });

  describe('connected integration row details', () => {
    it('shows the Slack request URL and a copy button for a Slack integration', () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[
            makeIntegration({
              id: 8,
              name: 'Acme Slack',
              provider: 'slack',
              slackRequestUrl: 'https://hooks.aixle.dev/slack/req',
            }),
          ]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('https://hooks.aixle.dev/slack/req')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: /Request URL/i })).toBeInTheDocument();
    });

    it('shows the Coder instance URL on a Coder integration row', () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[
            makeIntegration({
              id: 9,
              name: 'Acme Coder',
              provider: 'coder',
              coderUrl: 'https://coder.aixle.dev',
            }),
          ]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('https://coder.aixle.dev')).toBeInTheDocument();
    });
  });

  describe('Coder settings', () => {
    const coderIntegration = (overrides: Partial<Integration> = {}) =>
      makeIntegration({
        id: 9,
        name: 'Acme Coder',
        provider: 'coder',
        scopeIndicator: 'project',
        coderUrl: 'https://coder.aixle.dev',
        coderDefaultTemplate: 'aws-ec2-spot-v1',
        coderMachinePrefix: 'aixle-prod',
        coderLockTtlMinutes: 120,
        coderHost: 'coder.aixle.dev',
        missingSettings: [],
        ...overrides,
      });

    // The templates the stored token can see, read when the settings open.
    beforeEach(() => {
      answerFetch({
        'GET /projects/42/integrations/9/coder_template_list': { templates: ['aws-ec2-spot-v1', 'other'] },
      });
    });

    it('shows the allocator settings on the row', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('template aws-ec2-spot-v1 · prefix aixle-prod · lock 120m')).toBeInTheDocument();
    });

    it('calls out a missing default template, which is what stops the pool from growing', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration({ coderDefaultTemplate: null, coderMachinePrefix: null })]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('no default template · no prefix · lock 120m')).toBeInTheDocument();
    });

    it('shows what a connection made before the required settings still lacks', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[
            coderIntegration({
              coderDefaultTemplate: null,
              coderMachinePrefix: null,
              missingSettings: ['default_template', 'machine_prefix'],
            }),
          ]}
        />,
        { props: settingsProps },
      );

      expect(screen.getByText('Needs default template and machine prefix')).toBeInTheDocument();
    });

    it('saving the edit form patches the integration with the template chosen from the token’s list', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration({ coderDefaultTemplate: null })]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Edit settings for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Coder settings/i });

      // Prefilled from the row, so an edit never silently drops the other fields.
      expect(within(dialog).getByLabelText(/Machine name prefix/)).toHaveValue('aixle-prod');
      expect(within(dialog).getByRole('button', { name: 'Save' })).toBeDisabled();

      const template = within(dialog).getByRole('combobox', { name: /Default template/ });
      await waitFor(() => expect(template).toBeEnabled());
      await userEvent.click(template);
      await userEvent.click(await screen.findByRole('option', { name: 'aws-ec2-spot-v1' }));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Save' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/projects/42/integrations/9',
        { defaultTemplate: 'aws-ec2-spot-v1', machinePrefix: 'aixle-prod', lockTtlMinutes: 120 },
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('shows the server message in the form when the stored token’s template lookup fails', async () => {
      answerFetch({
        'GET /projects/42/integrations/9/coder_template_list': jsonResponse(
          { error: 'unreachable', message: 'Coder at coder.aixle.dev could not be reached.' },
          422,
        ),
      });
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Edit settings for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Coder settings/i });

      expect(await within(dialog).findByText('Coder at coder.aixle.dev could not be reached.')).toBeInTheDocument();
    });

    it('asks browsers and password managers not to fill the replacement token', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Replace token for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });

      expect(within(dialog).getByLabelText('Session Token')).toHaveAttribute('autocomplete', 'new-password');
    });

    it('does not save without a prefix', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Edit settings for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Coder settings/i });

      await userEvent.clear(within(dialog).getByLabelText(/Machine name prefix/));

      expect(within(dialog).getByRole('button', { name: 'Save' })).toBeDisabled();
    });

    it('closes the settings it opened with, untouched, without asking', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Edit settings for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Coder settings/i });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Coder settings/i })).not.toBeInTheDocument());
      expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
    });

    it('asks before closing over an edited setting, and closes on Discard', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Edit settings for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Coder settings/i });
      await userEvent.type(within(dialog).getByLabelText(/Machine name prefix/), '-eu');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Clear' }));

      const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
      expect(screen.getByRole('dialog', { name: /Coder settings/i })).toBeInTheDocument();
      await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Coder settings/i })).not.toBeInTheDocument());
      expect(router.patch).not.toHaveBeenCalled();
    });

    it('tests the connection and replaces its session token from the row', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Test connection for Acme Coder' }));
      expect(router.post).toHaveBeenCalledWith('/projects/42/integrations/9/test_connection', {}, expect.anything());

      await userEvent.click(screen.getByRole('button', { name: 'Replace token for Acme Coder' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });
      await userEvent.type(within(dialog).getByLabelText('Session Token'), 'tok-new');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Replace' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/projects/42/integrations/9',
        { sessionToken: 'tok-new' },
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('hides the edit action for a company-wide integration in a project context', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[coderIntegration({ scopeIndicator: 'company' })]}
        />,
        { props: settingsProps },
      );

      expect(screen.queryByRole('button', { name: /Edit settings/i })).not.toBeInTheDocument();
    });
  });

  describe('GitLab token', () => {
    const gitlabIntegration = (overrides: Partial<Integration> = {}) =>
      makeIntegration({ id: 11, name: 'alice', provider: 'gitlab', scopeIndicator: 'project', ...overrides });

    it('says why a connection needs attention', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[
            gitlabIntegration({
              status: 'error',
              settings: { error: "GitLab no longer accepts this connection's token. Replace the token." },
            }),
          ]}
        />,
        { props: settingsProps },
      );

      expect(
        screen.getByText("GitLab no longer accepts this connection's token. Replace the token."),
      ).toBeInTheDocument();
    });

    it('replaces the token and keeps the dialog open when GitLab refuses the new one', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[gitlabIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Replace token for alice' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });
      await userEvent.type(within(dialog).getByLabelText('Personal Access Token'), 'glpat-new');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Replace' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/projects/42/integrations/11',
        { personalAccessToken: 'glpat-new' },
        expect.objectContaining({ preserveScroll: true }),
      );

      const options = vi.mocked(router.patch).mock.lastCall?.[2] as
        { onError?: (errors: Record<string, string>) => void } | undefined;
      act(() => options?.onError?.({ personalAccessToken: 'GitLab rejected this token.' }));

      expect(within(dialog).getByText('GitLab rejected this token.')).toBeInTheDocument();
    });

    it('closes the replace-token dialog straight away while it is empty', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[gitlabIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Replace token for alice' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Replace token/i })).not.toBeInTheDocument());
      expect(screen.queryByRole('dialog', { name: 'Discard unsaved changes?' })).not.toBeInTheDocument();
    });

    it('asks before throwing away a pasted replacement token', async () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[gitlabIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Replace token for alice' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });
      await userEvent.type(within(dialog).getByLabelText('Personal Access Token'), 'glpat-new');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

      const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
      expect(screen.getByRole('dialog', { name: /Replace token/i })).toBeInTheDocument();
      await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

      await waitFor(() => expect(screen.queryByRole('dialog', { name: /Replace token/i })).not.toBeInTheDocument());
      expect(router.patch).not.toHaveBeenCalled();
    });

    it('offers no token actions to a viewer', () => {
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={[gitlabIntegration()]}
        />,
        { props: { ...settingsProps, projectPermissions: { canExecute: false, canManage: false } } },
      );

      expect(screen.queryByRole('button', { name: /Replace token/i })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /Test connection/i })).not.toBeInTheDocument();
    });
  });
  // == Microsoft Teams ==

  it('offers Microsoft Teams in a project when the deployment has a bot, and asks the server for a link', async () => {
    const { rerender } = renderPage(
      <IntegrationsContent title="Integrations" basePath="/company/projects/1/integrations" integrations={[]} />,
      { props: settingsProps },
    );
    await userEvent.click(screen.getByRole('button', { name: /Connect/ }));
    expect(screen.queryByRole('menuitem', { name: 'Microsoft Teams' })).not.toBeInTheDocument();

    rerender(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        teams={{ enabled: true }}
      />,
    );
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Microsoft Teams' }));
    const dialog = await screen.findByRole('dialog', { name: 'Connect Microsoft Teams' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/1/integrations/teams_connect',
      { scope: 'project' },
      expect.anything(),
    );
  });

  it('sends the Microsoft 365 organization a project names, so one already approved connects at once', async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        teams={{ enabled: true }}
      />,
      {
        props: { ...settingsProps, projectPermissions: { canExecute: true, canManage: true, canManageCompany: true } },
      },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Microsoft Teams' }));
    const dialog = await screen.findByRole('dialog', { name: 'Connect Microsoft Teams' });
    expect(within(dialog).getByText(/link for an administrator/)).toBeInTheDocument();
    expect(within(dialog).queryByRole('textbox', { name: 'Microsoft 365 organization' })).not.toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('radio', { name: 'Only this project' }));
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Microsoft 365 organization' }), ' contoso.com ');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/1/integrations/teams_connect',
      { scope: 'project', organization: 'contoso.com' },
      expect.anything(),
    );
  });

  it('offers Microsoft Teams on an empty page too, for the whole company when a company admin asks', async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        teams={{ enabled: true }}
      />,
      {
        props: { ...settingsProps, projectPermissions: { canExecute: true, canManage: true, canManageCompany: true } },
      },
    );

    await userEvent.click(screen.getByRole('button', { name: 'Microsoft Teams' }));
    const dialog = await screen.findByRole('dialog', { name: 'Connect Microsoft Teams' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Continue' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/1/integrations/teams_connect',
      { scope: 'company' },
      expect.anything(),
    );
  });

  it('shows the approval link once, right after it was made', async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[]}
        teams={{ enabled: true }}
      />,
      { props: { ...settingsProps, flash: { teamsApprovalUrl: 'https://flow.test/integrations/teams/approve/abc' } } },
    );

    const dialog = await screen.findByRole('dialog', { name: 'Connect Microsoft Teams' });
    expect(within(dialog).getByRole('textbox', { name: 'Approval link' })).toHaveValue(
      'https://flow.test/integrations/teams/approve/abc',
    );
    await userEvent.click(within(dialog).getByRole('button', { name: 'Done' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('says which organization a Teams connection serves, or that it waits for approval', async () => {
    const companyAdmin = { canExecute: true, canManage: true, canManageCompany: true };
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        teams={{ enabled: true }}
        integrations={[
          makeIntegration({
            id: 5,
            name: 'Microsoft Teams (contoso.com)',
            provider: 'teams',
            teamsOrganization: 'contoso.com',
            teamsApprovedBy: 'Megan Bowen',
            teamsFileAccess: true,
          }),
          makeIntegration({ id: 6, name: 'Microsoft Teams', provider: 'teams', status: 'inactive' }),
        ]}
      />,
      { props: { ...settingsProps, projectPermissions: companyAdmin } },
    );

    expect(screen.getByText('contoso.com · approved by Megan Bowen · files on')).toBeInTheDocument();
    expect(
      screen.getByRole('link', { name: 'Download the Teams app for Microsoft Teams (contoso.com)' }),
    ).toHaveAttribute('href', '/company/projects/1/integrations/5/teams_package');
    expect(screen.getByText('Waiting for a Microsoft 365 administrator to approve')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'New approval link for Microsoft Teams' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/1/integrations/6/teams_link', {}, expect.anything());
    // A connected organization gets one too: the way back to its approval page.
    expect(
      screen.getByRole('button', { name: 'New approval link for Microsoft Teams (contoso.com)' }),
    ).toBeInTheDocument();
  });

  it("keeps a company-wide Teams connection's approval link to company admins", () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        teams={{ enabled: true }}
        integrations={[
          makeIntegration({ id: 6, name: 'Microsoft Teams', provider: 'teams', status: 'inactive' }),
          makeIntegration({
            id: 7,
            name: 'Project Teams',
            provider: 'teams',
            status: 'inactive',
            scopeIndicator: 'project',
          }),
        ]}
      />,
      { props: settingsProps },
    );

    expect(screen.queryByRole('button', { name: 'New approval link for Microsoft Teams' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'New approval link for Project Teams' })).toBeInTheDocument();
  });

  it("offers sharing a project's Slack connection with every project to company admins only", () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[makeIntegration({ id: 8, name: 'Acme Slack', provider: 'slack', scopeIndicator: 'project' })]}
      />,
      { props: settingsProps },
    );

    expect(screen.queryByRole('button', { name: 'Share Acme Slack with the whole company' })).not.toBeInTheDocument();
  });

  it("lets a company admin share a project's Slack connection with every project", async () => {
    renderPage(
      <IntegrationsContent
        title="Integrations"
        basePath="/company/projects/1/integrations"
        integrations={[
          makeIntegration({ id: 8, name: 'Acme Slack', provider: 'slack', scopeIndicator: 'project' }),
          makeIntegration({ id: 9, name: 'Globex Slack', provider: 'slack', scopeIndicator: 'company' }),
        ]}
      />,
      {
        props: { ...settingsProps, projectPermissions: { canExecute: true, canManage: true, canManageCompany: true } },
      },
    );

    expect(screen.queryByRole('button', { name: 'Share Globex Slack with the whole company' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Share Acme Slack with the whole company' }));
    const dialog = await screen.findByRole('dialog', { name: 'Share with the whole company' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Share' }));

    await waitFor(() =>
      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/1/integrations/8',
        { scope: 'company' },
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  describe('the channels of a Slack or Teams connection', () => {
    const CHANNELS = '/api/v1/projects/1/chat_channels';
    const CODES = '/api/v1/projects/1/chat_connect_codes';
    const acmeSlack = makeIntegration({ id: 8, name: 'Acme Slack', provider: 'slack' });

    const openChannels = async (name = 'Acme Slack') => {
      await userEvent.click(screen.getByRole('button', { name: `Channels for ${name}` }));
      return screen.findByRole('dialog', { name: /channels$/ });
    };

    const renderProject = (integrations: Integration[], props: Record<string, unknown> = {}) =>
      renderPage(
        <IntegrationsContent
          title="Integrations"
          basePath="/company/projects/1/integrations"
          projectId={1}
          slack={{ enabled: true }}
          teams={{ enabled: true }}
          integrations={integrations}
        />,
        { props: { ...settingsProps, ...props } },
      );

    afterEach(() => {
      vi.useRealTimers();
      vi.restoreAllMocks();
    });

    it("opens the channels in one connection's workspace, with who connected them", async () => {
      const fetchSpy = answerFetch({
        [`GET ${CHANNELS}`]: {
          channels: [
            buildConnectedChatChannel(),
            buildConnectedChatChannel({ id: 12, name: 'ops', label: '#ops', requested_by: null, posted_by: 'Olo' }),
          ],
        },
      });
      renderProject([acmeSlack]);

      expect(screen.queryByRole('list', { name: 'Slack channels' })).not.toBeInTheDocument();
      const dialog = await openChannels();
      expect(dialog).toHaveAccessibleName('Slack channels');
      expect(within(dialog).getByText(/^Channels in/)).toHaveTextContent(
        /^Channels in Acme Slack that this project can use\./,
      );

      const list = await within(dialog).findByRole('list', { name: 'Slack channels' });
      expect(within(list).getAllByRole('listitem')).toHaveLength(2);
      expect(within(list).getByText('#deploys')).toBeInTheDocument();
      expect(within(list).getByText(/^connected by Jane Doe · posted by ivan · /)).toBeInTheDocument();
      expect(within(list).getByText(/^posted by Olo · /)).toBeInTheDocument();
      expect(fetchSpy).toHaveBeenCalledWith(`${CHANNELS}?provider=slack&integration_id=8`, expect.anything());
    });

    it('gives every Slack workspace the company connected its own list', async () => {
      const fetchSpy = answerFetch({ [`GET ${CHANNELS}`]: { channels: [] } });
      renderProject([
        acmeSlack,
        makeIntegration({ id: 9, name: 'Ops Slack', provider: 'slack', scopeIndicator: 'project' }),
      ]);

      expect(screen.getByRole('button', { name: 'Channels for Acme Slack' })).toBeInTheDocument();
      const ops = await openChannels('Ops Slack');
      expect(within(ops).getByText(/^Channels in/)).toHaveTextContent(
        /^Channels in Ops Slack that this project can use\./,
      );
      expect(await within(ops).findByText(/No channel is connected yet/)).toBeInTheDocument();
      expect(fetchSpy).toHaveBeenCalledWith(`${CHANNELS}?provider=slack&integration_id=9`, expect.anything());
    });

    it("links to the bot's confirmation in the channel, where the server has one", async () => {
      const permalink = 'https://acme.slack.com/archives/C042/p1761123456000100';
      answerFetch({
        [`GET ${CHANNELS}`]: {
          channels: [
            buildConnectedChatChannel({ confirmation_url: permalink }),
            buildConnectedChatChannel({ id: 12, name: 'ops', label: '#ops' }),
          ],
        },
      });
      const { unmount } = renderProject([acmeSlack]);

      const list = await within(await openChannels()).findByRole('list', { name: 'Slack channels' });
      const [deploys, ops] = within(list).getAllByRole('listitem');
      const link = within(deploys).getByRole('link', { name: 'View in Slack' });
      expect(link).toHaveAttribute('href', permalink);
      expect(link).toHaveAttribute('target', '_blank');
      expect(link).toHaveAttribute('rel', 'noreferrer');
      expect(within(ops).queryByRole('link')).not.toBeInTheDocument();
      unmount();

      const message = 'https://teams.microsoft.com/l/message/19%3Aabc%40thread.tacv2/1761123456000';
      answerFetch({
        [`GET ${CHANNELS}`]: {
          channels: [
            buildConnectedChatChannel({
              id: 21,
              name: 'General',
              label: 'General',
              team_name: 'Sales',
              provider: 'teams',
              confirmation_url: message,
            }),
          ],
        },
      });
      renderProject([makeIntegration({ id: 5, name: 'Microsoft Teams', provider: 'teams' })]);

      const teamsDialog = await openChannels('Microsoft Teams');
      const teamsList = await within(teamsDialog).findByRole('list', { name: 'Microsoft Teams channels' });
      expect(within(teamsList).getByRole('link', { name: 'View in Teams' })).toHaveAttribute('href', message);
    });

    it('lists none for a Teams connection still waiting for approval, nor without a project', () => {
      const pendingTeams = makeIntegration({ id: 6, name: 'Microsoft Teams', provider: 'teams', status: 'inactive' });
      const { unmount } = renderProject([pendingTeams]);

      expect(screen.queryByRole('button', { name: /^Channels for/ })).not.toBeInTheDocument();
      unmount();

      renderPage(
        <IntegrationsContent title="Integrations" basePath="/company/integrations" integrations={[acmeSlack]} />,
        {
          props: settingsProps,
        },
      );
      expect(screen.queryByRole('button', { name: /^Channels for/ })).not.toBeInTheDocument();
    });

    it('connects a channel with a code posted in it, and lists it', async () => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
      const issued = buildChatConnectCode({ expires_at: new Date(Date.now() + 600_000).toISOString() });
      let channels: ReturnType<typeof buildConnectedChatChannel>[] = [];
      let state: 'pending' | 'redeemed' = 'pending';
      const fetchSpy = answerFetch({
        [`GET ${CHANNELS}`]: () => ({ channels }),
        [`POST ${CODES}`]: jsonResponse(issued, 201),
        [`GET ${CODES}/31`]: () => ({
          ...issued,
          state,
          ...(state === 'redeemed' ? { channel: buildChatChannel() } : {}),
        }),
      });
      renderProject([acmeSlack]);

      const channelsDialog = await openChannels();
      expect(await within(channelsDialog).findByText(/No channel is connected yet/)).toBeInTheDocument();
      await userEvent.click(within(channelsDialog).getByRole('button', { name: 'Connect a channel' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect a Slack channel' });
      expect(within(dialog).getByText(/^A channel in/)).toHaveTextContent(
        'A channel in Acme Slack. Posted in another workspace, the code connects nothing.',
      );
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Channel' }), 'deploys');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Get code' }));
      expect(await within(dialog).findByRole('textbox', { name: 'Message to post' })).toHaveValue(
        'connect aixle-7F3K9QXM',
      );
      const request = fetchSpy.mock.calls.find(([url, init]) => url === CODES && init?.method === 'POST');
      expect(JSON.parse(request?.[1]?.body as string)).toEqual({
        provider: 'slack',
        channel: 'deploys',
        integration_id: 8,
      });

      channels = [buildConnectedChatChannel()];
      state = 'redeemed';
      await act(() => vi.advanceTimersByTimeAsync(3000));

      expect(await within(dialog).findByText('Connected to #deploys')).toBeInTheDocument();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Done' }));
      const back = await screen.findByRole('dialog', { name: 'Slack channels' });
      expect(await within(back).findByRole('list', { name: 'Slack channels' })).toHaveTextContent('#deploys');
    });

    it('disconnects a channel only after saying what that switches off', async () => {
      const fetchSpy = answerFetch({
        [`GET ${CHANNELS}`]: { channels: [buildConnectedChatChannel()] },
        [`DELETE ${CHANNELS}/11`]: new Response(null, { status: 204 }),
      });
      renderProject([acmeSlack]);

      const channelsDialog = await openChannels();
      await userEvent.click(await within(channelsDialog).findByRole('button', { name: 'Disconnect #deploys' }));
      const dialog = await screen.findByRole('dialog', { name: 'Disconnect channel' });
      expect(within(dialog).getByText(/Chat triggers listening there switch off/)).toBeInTheDocument();
      expect(fetchSpy).not.toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ method: 'DELETE' }));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));

      await waitFor(() =>
        expect(fetchSpy).toHaveBeenCalledWith(`${CHANNELS}/11`, expect.objectContaining({ method: 'DELETE' })),
      );
      expect(await screen.findByText(/No channel is connected yet/)).toBeInTheDocument();
      expect(screen.queryByRole('list', { name: 'Slack channels' })).not.toBeInTheDocument();
    });

    it('shows the channels to a read-only member without the controls', async () => {
      answerFetch({ [`GET ${CHANNELS}`]: { channels: [buildConnectedChatChannel()] } });
      renderProject([acmeSlack], { projectPermissions: { canExecute: false, canManage: false } });

      const dialog = await openChannels();
      expect(await within(dialog).findByText('#deploys')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Connect a channel' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Disconnect #deploys' })).not.toBeInTheDocument();
    });
  });

  describe('Atlassian entry and Bitbucket', () => {
    const bitbucketIntegration = (overrides: Partial<Integration> = {}) =>
      makeIntegration({
        id: 21,
        name: 'acme',
        provider: 'bitbucket',
        scopeIndicator: 'project',
        bitbucketAuthMode: 'token',
        bitbucketWorkspace: 'acme',
        bitbucketTokenKind: 'access_token',
        ...overrides,
      });

    const renderProject = (integrations: Integration[] = [], appModeEnabled = false) =>
      renderPage(
        <IntegrationsContent
          title="Project Integrations"
          basePath="/projects/42/integrations"
          integrations={integrations}
          jira={{ oauthEnabled: false }}
          bitbucket={{ appModeEnabled, installUrl: appModeEnabled ? 'https://developer.atlassian.com/install' : null }}
        />,
        { props: settingsProps },
      );

    const openChooser = async () => {
      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
      await userEvent.click(await screen.findByRole('menuitem', { name: 'Atlassian' }));
      return screen.findByRole('dialog', { name: 'Connect Atlassian' });
    };

    it('offers one Atlassian entry instead of separate Jira and Bitbucket ones', async () => {
      renderProject([makeIntegration()]);

      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));

      expect(await screen.findByRole('menuitem', { name: 'Atlassian' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'Jira' })).not.toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'Bitbucket' })).not.toBeInTheDocument();
    });

    it('offers Atlassian in the empty state of a project', () => {
      renderProject();

      expect(screen.getByRole('button', { name: 'Atlassian' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Jira' })).not.toBeInTheDocument();
    });

    it('does not offer Atlassian on the company page', async () => {
      renderPage(
        <IntegrationsContent
          title="Company Integrations"
          basePath="/company/integrations"
          integrations={[makeIntegration()]}
        />,
        { props: settingsProps },
      );

      await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
      expect(await screen.findByRole('menuitem', { name: 'GitHub' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: 'Atlassian' })).not.toBeInTheDocument();
    });

    it('the chooser shows both products and which this project already connected', async () => {
      renderProject([bitbucketIntegration()]);

      const chooser = await openChooser();

      const bitbucketCard = within(chooser).getByRole('button', { name: 'Connect Bitbucket' });
      expect(within(bitbucketCard).getByText('Connected')).toBeInTheDocument();
      expect(within(bitbucketCard).getByText('Repositories, pull requests and CI gates')).toBeInTheDocument();
      const jiraCard = within(chooser).getByRole('button', { name: 'Connect Jira' });
      expect(within(jiraCard).queryByText('Connected')).not.toBeInTheDocument();
      expect(
        within(jiraCard).getByText('Issues as trackers: tracker triggers and the tracker_* tools'),
      ).toBeInTheDocument();
    });

    it('the chooser does not call a connection that is in error connected', async () => {
      renderProject([bitbucketIntegration({ status: 'error' })]);

      const chooser = await openChooser();

      const bitbucketCard = within(chooser).getByRole('button', { name: 'Connect Bitbucket' });
      expect(within(bitbucketCard).getByText('Needs attention')).toBeInTheDocument();
      expect(within(bitbucketCard).queryByText('Connected')).not.toBeInTheDocument();
    });

    it('the Jira card opens the Jira flow, and closing it comes back to the chooser', async () => {
      renderProject();

      const chooser = await openChooser();
      await userEvent.click(within(chooser).getByRole('button', { name: 'Connect Jira' }));

      const jira = await screen.findByRole('dialog', { name: 'Connect Jira' });
      expect(within(jira).getByRole('textbox', { name: 'Jira site' })).toBeInTheDocument();
      await userEvent.click(within(jira).getByRole('button', { name: 'Cancel' }));

      expect(await screen.findByRole('dialog', { name: 'Connect Atlassian' })).toBeInTheDocument();
      await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Connect Jira' })).not.toBeInTheDocument());
    });

    it('the Bitbucket card opens the Bitbucket flow on the token path when the deployment has no app', async () => {
      renderProject();

      const chooser = await openChooser();
      await userEvent.click(within(chooser).getByRole('button', { name: 'Connect Bitbucket' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Bitbucket' });

      expect(within(dialog).getByRole('radio', { name: /Install the Aixle Flow app/ })).toBeDisabled();
      expect(within(dialog).getByRole('radio', { name: /Paste an access token or API token/ })).toBeChecked();
      expect(within(dialog).getByRole('button', { name: 'Connect' })).toBeDisabled();

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Workspace' }), 'acme');
      await userEvent.type(within(dialog).getByLabelText('Token'), 'bb-secret');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));

      expect(router.post).toHaveBeenCalledWith(
        '/projects/42/integrations',
        { provider: 'bitbucket', workspace: 'acme', token: 'bb-secret' },
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('keeps the Bitbucket dialog open with each field’s reason when Bitbucket refuses', async () => {
      renderProject();

      const chooser = await openChooser();
      await userEvent.click(within(chooser).getByRole('button', { name: 'Connect Bitbucket' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Bitbucket' });
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Workspace' }), 'acme');
      await userEvent.type(within(dialog).getByLabelText('Token'), 'bb-bad{Enter}');

      const options = vi.mocked(router.post).mock.lastCall?.[2] as
        { onError?: (errors: Record<string, string>) => void } | undefined;
      act(() => options?.onError?.({ token: 'Bitbucket rejected this token.' }));

      expect(within(dialog).getAllByText('Bitbucket rejected this token.').length).toBeGreaterThan(0);
      expect(screen.getByRole('dialog', { name: 'Connect Bitbucket' })).toBeInTheDocument();
    });

    it('opens on the app path when the deployment registered the Forge app', async () => {
      renderProject([], true);

      const chooser = await openChooser();
      await userEvent.click(within(chooser).getByRole('button', { name: 'Connect Bitbucket' }));
      const dialog = await screen.findByRole('dialog', { name: 'Connect Bitbucket' });

      expect(within(dialog).getByRole('radio', { name: /Install the Aixle Flow app/ })).toBeChecked();
      expect(within(dialog).queryByLabelText('Token')).not.toBeInTheDocument();
    });

    it('a token connection names its workspace and kind, and replaces its token with the Bitbucket payload', async () => {
      renderProject([bitbucketIntegration()]);

      expect(screen.getByText('acme · access token')).toBeInTheDocument();
      await userEvent.click(screen.getByRole('button', { name: 'Replace token for acme' }));
      const dialog = await screen.findByRole('dialog', { name: /Replace token/i });
      expect(within(dialog).getByText(/Bitbucket access token or API token for acme/)).toBeInTheDocument();
      await userEvent.type(within(dialog).getByLabelText('Token'), 'bb-new');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Replace' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/projects/42/integrations/21',
        { token: 'bb-new' },
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('an app connection can be tested but has no token to replace, and says when the app went silent', async () => {
      renderProject([
        bitbucketIntegration({
          bitbucketAuthMode: 'app',
          bitbucketTokenKind: null,
          bitbucketInstallationStatus: 'active',
          bitbucketLastHeardAt: new Date(Date.now() - 40 * 60_000).toISOString(),
        }),
      ]);

      expect(screen.getByText('acme · Aixle Flow app')).toBeInTheDocument();
      expect(screen.getByText('Aixle Flow app silent for 40 min')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Replace token for acme' })).not.toBeInTheDocument();
      await userEvent.click(screen.getByRole('button', { name: 'Test connection for acme' }));

      expect(router.post).toHaveBeenCalledWith(
        '/projects/42/integrations/21/test_connection',
        {},
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('an app connection whose app was removed says so', () => {
      renderProject([bitbucketIntegration({ bitbucketAuthMode: 'app', bitbucketInstallationStatus: 'uninstalled' })]);

      expect(screen.getByText('The Aixle Flow app was removed from this workspace')).toBeInTheDocument();
    });
  });
});
