import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import type { Integration } from '@/types/generated';
import { buildIntegration } from 'test/factories/integration';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import IntegrationsPage from './IntegrationsPage';

const project = { id: 7, name: 'Aixle Core' };

const integration = (overrides: Partial<Integration> = {}): Integration =>
  buildIntegration({
    id: 1,
    name: 'octo-org',
    provider: 'github',
    status: 'active',
    scopeIndicator: 'project',
    githubUrl: null,
    connectedBy: { id: 1, name: 'Dana Scully' },
    createdAt: '2026-01-01T00:00:00Z',
    ...overrides,
  });

describe('Projects/Integrations/IntegrationsPage', () => {
  it('renders the empty state with connect CTAs when there are no integrations', () => {
    renderAuthedPage(<IntegrationsPage />, { props: { project, integrations: [] } });

    expect(screen.getByRole('heading', { name: 'Integrations' })).toBeInTheDocument();
    expect(screen.getByText('No integrations connected')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'GitHub' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'GitLab' })).toBeInTheDocument();
  });

  it('lists project and company integrations in the unified table with a Scope badge', () => {
    renderAuthedPage(<IntegrationsPage />, {
      props: {
        project,
        integrations: [
          integration({ id: 1, name: 'project-repo', scopeIndicator: 'project' }),
          integration({ id: 2, name: 'company-repo', scopeIndicator: 'company' }),
        ],
      },
    });

    expect(screen.getByText('project-repo')).toBeInTheDocument();
    expect(screen.getByText('company-repo')).toBeInTheDocument();
    expect(screen.getByText('project')).toBeInTheDocument();
    expect(screen.getByText('company')).toBeInTheDocument();
  });

  it('opens the GitLab connect modal from the Connect menu and blocks submit with an empty token', async () => {
    renderAuthedPage(<IntegrationsPage />, { props: { project, integrations: [] } });

    await userEvent.click(screen.getByRole('button', { name: 'Connect' }));
    await userEvent.click(screen.getByRole('menuitem', { name: 'GitLab' }));

    const dialog = await screen.findByRole('dialog', { name: 'Connect GitLab' });
    expect(within(dialog).getByLabelText('Personal Access Token')).toBeInTheDocument();

    // Empty PAT keeps the submit disabled and never hits the backend.
    await userEvent.click(within(dialog).getByRole('button', { name: 'Connect' }));
    expect(router.post).not.toHaveBeenCalled();
  });

  // A company-wide install (Slack) has no page of its own: a company admin
  // removes it from any project, and nobody else sees the control.
  it('offers removal of a company-wide integration only to a company admin', async () => {
    const slack = integration({ id: 9, name: 'acme-slack', provider: 'slack', scopeIndicator: 'company' });

    const { unmount } = renderAuthedPage(<IntegrationsPage />, {
      props: { project, integrations: [slack], projectPermissions: { canExecute: true, canManage: true } },
    });
    expect(screen.getByRole('button', { name: 'Channels for acme-slack' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Remove' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<IntegrationsPage />, {
      props: {
        project,
        integrations: [slack],
        projectPermissions: { canExecute: true, canManage: true, canManageCompany: true },
      },
    });
    expect(screen.getByRole('button', { name: 'Remove' })).toBeInTheDocument();
  });

  it('shows Google Workspace as a company integration that is managed in Company settings, never removed here', () => {
    const google = integration({
      id: 5,
      name: 'Google Workspace',
      provider: 'google_workspace',
      scopeIndicator: 'company',
    });

    const { unmount } = renderAuthedPage(<IntegrationsPage />, {
      props: { project, integrations: [google], projectPermissions: { canExecute: true, canManage: true } },
    });
    const row = screen.getByRole('row', { name: /Google Workspace/ });
    expect(within(row).getByText('Each person connects their own account')).toBeInTheDocument();
    expect(within(row).getByRole('link', { name: 'My connection' })).toHaveAttribute('href', '/profile/connections');
    expect(within(row).queryByRole('link', { name: 'Manage Google Workspace' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<IntegrationsPage />, {
      props: {
        project,
        integrations: [google],
        projectPermissions: { canExecute: true, canManage: true, canManageCompany: true },
      },
    });
    const adminRow = screen.getByRole('row', { name: /Google Workspace/ });
    expect(within(adminRow).getByRole('link', { name: 'Manage Google Workspace' })).toHaveAttribute(
      'href',
      '/company/settings/google_workspace',
    );
    expect(within(adminRow).queryByRole('button', { name: 'Remove' })).not.toBeInTheDocument();
  });

  it('confirms removal of a project integration and fires router.delete', async () => {
    renderAuthedPage(<IntegrationsPage />, {
      props: { project, integrations: [integration({ id: 42, name: 'doomed-repo' })] },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Remove' }));

    const confirm = await screen.findByRole('dialog', { name: 'Remove Integration' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Remove' }));

    expect(router.delete).toHaveBeenCalledWith(
      '/company/projects/7/integrations/42',
      expect.objectContaining({ preserveScroll: true }),
    );
  });
});
