import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildSharedProps, renderPage, screen, userEvent } from 'test/renderPage';

import AgencyProposal from './Proposal';

const LINK = '/agency_proposals/prop-456';

const render = (props: Record<string, unknown> = {}) =>
  renderPage(<AgencyProposal />, {
    url: LINK,
    props: {
      ...buildSharedProps({ currentUser: null }),
      state: 'create',
      agencyName: 'Northwind Partners',
      workspaceName: 'Acme',
      email: 'boss@acme.test',
      terms: true,
      errors: {},
      ...props,
    },
  });

describe('Agency/Proposal', () => {
  it('says who proposed the workspace and that the agency works in it', () => {
    render();

    expect(screen.getByRole('heading', { name: 'Create Acme' })).toBeInTheDocument();
    expect(screen.getByText(/proposed a workspace for your company/)).toBeInTheDocument();
    expect(screen.getByText(/people work in the workspace, with the roles the agency gives them/)).toBeInTheDocument();
    expect(screen.getByText('acme.test')).toBeInTheDocument();
    expect(screen.getByText('Creating it signs you in as boss@acme.test.')).toBeInTheDocument();
  });

  it('creates the workspace with the Terms accepted', async () => {
    render();

    await userEvent.click(screen.getByRole('checkbox', { name: /I am authorized to bind this organization/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Create workspace' }));

    expect(router.post).toHaveBeenCalledWith('/agency_proposals/prop-456', { accept_terms: true }, expect.any(Object));
  });

  it('asks for no Terms where nothing has to be accepted', async () => {
    render({ terms: false });

    expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Create workspace' }));

    expect(router.post).toHaveBeenCalledWith('/agency_proposals/prop-456', { accept_terms: false }, expect.any(Object));
  });

  it('shows why the server refused, on the Terms and above the form', () => {
    render({
      errors: {
        acceptTerms: ['The Terms of Service and Aixle User Terms of Use must be accepted to create a workspace'],
        emailDomain: ['Email domain already has a workspace — ask someone there to invite you'],
      },
    });

    expect(screen.getByText(/must be accepted to create a workspace/)).toBeInTheDocument();
    expect(screen.getByText(/already has a workspace/)).toBeInTheDocument();
  });

  it('sends someone signed in as another person to log out first', async () => {
    render({ state: 'wrong_account', currentUser: buildSharedProps().currentUser });

    expect(screen.getByText('boss@acme.test')).toBeInTheDocument();
    expect(screen.getByText('test@example.com')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Log out and continue' }));

    expect(router.delete).toHaveBeenCalledWith('/logout', expect.objectContaining({ onFinish: expect.any(Function) }));
  });

  it('explains a dead link', () => {
    render({ state: 'expired', agencyName: null, workspaceName: null, email: null });

    expect(screen.getByRole('heading', { name: 'This link is no longer valid' })).toBeInTheDocument();
  });
});
