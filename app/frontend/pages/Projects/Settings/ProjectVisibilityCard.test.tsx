import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { ProjectVisibilityCard } from './ProjectVisibilityCard';

describe('Projects/Settings/ProjectVisibilityCard', () => {
  it('lets the owner make the project private once they confirm', async () => {
    renderPage(<ProjectVisibilityCard projectId={7} visibility="company_admins" canChange hasMembers={false} />);

    expect(screen.getByRole('radio', { name: 'Company admins' })).toBeChecked();
    await userEvent.click(screen.getByRole('radio', { name: 'Only me' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/admins and owners lose access/)).toBeInTheDocument();
    expect(router.patch).not.toHaveBeenCalled();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Change' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/settings',
      { project: { visibility: 'private' } },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('shows anyone but the owner who sees the project, without letting them change it', () => {
    renderPage(<ProjectVisibilityCard projectId={7} visibility="company_owners" canChange={false} hasMembers />);

    expect(screen.getByRole('radio', { name: 'Company owners' })).toBeChecked();
    for (const name of ['Company admins', 'Company owners', 'Only me']) {
      expect(screen.getByRole('radio', { name })).toBeDisabled();
    }
    expect(screen.getByText('Only the project’s owner can change who sees it.')).toBeInTheDocument();
  });

  it('keeps Only me out of reach while the project has members', () => {
    renderPage(<ProjectVisibilityCard projectId={7} visibility="company_admins" canChange hasMembers />);

    expect(screen.getByRole('radio', { name: 'Only me' })).toBeDisabled();
    expect(screen.getByRole('radio', { name: 'Company owners' })).toBeEnabled();
    expect(screen.getByText(/Remove the project’s members first/)).toBeInTheDocument();
  });
});
