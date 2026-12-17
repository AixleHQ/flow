import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import type { GithubInstallationChoice } from './GithubConnectModal';
import { GithubInstallationPickModal } from './GithubInstallationPickModal';

const BASE = '/company/projects/1/integrations';

const CHOICES: GithubInstallationChoice[] = [
  { id: 11, accountLogin: 'acme', accountType: 'Organization', repositorySelection: 'all' },
  { id: 22, accountLogin: 'octodev', accountType: 'User', repositorySelection: 'selected' },
];

describe('GithubInstallationPickModal', () => {
  beforeEach(() => vi.mocked(router.post).mockClear());

  it('stays closed when GitHub listed nothing to pick from', () => {
    renderPage(<GithubInstallationPickModal choices={[]} basePath={BASE} />);

    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('lists each installation with its account kind and repository access', async () => {
    renderPage(<GithubInstallationPickModal choices={CHOICES} basePath={BASE} />);

    expect(await screen.findByRole('radio', { name: /acme/ })).toBeInTheDocument();
    expect(screen.getByText('Organization · all repositories')).toBeInTheDocument();
    expect(screen.getByText('Personal account · selected repositories')).toBeInTheDocument();
  });

  it('posts the picked installation, and only once one is picked', async () => {
    renderPage(<GithubInstallationPickModal choices={CHOICES} basePath={BASE} />);

    expect(await screen.findByRole('button', { name: 'Connect' })).toBeDisabled();
    await userEvent.click(screen.getByRole('radio', { name: /octodev/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Connect' }));

    expect(router.post).toHaveBeenCalledWith(
      `${BASE}/github_app_link_pick`,
      { installationId: 22 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('closes on Cancel without posting', async () => {
    renderPage(<GithubInstallationPickModal choices={CHOICES} basePath={BASE} />);

    await userEvent.click(await screen.findByRole('button', { name: 'Cancel' }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(router.post).not.toHaveBeenCalled();
  });
});
