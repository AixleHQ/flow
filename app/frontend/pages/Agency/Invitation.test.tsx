import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import AgencyInvitation from './Invitation';

const LINK = '/agency_invitations/tok-123';

const render = (props: Record<string, unknown>) =>
  renderPage(<AgencyInvitation />, {
    url: LINK,
    props: { agencyName: 'Northwind Partners', invitedEmail: 'ada@northwind.test', currentEmail: null, ...props },
  });

describe('Agency/Invitation', () => {
  it('accepts the invitation at the link it was opened from, signing a stranger in', async () => {
    render({ state: 'accept' });

    expect(screen.getByRole('heading', { name: 'Join Northwind Partners' })).toBeInTheDocument();
    expect(screen.getByText('Accepting signs you in as ada@northwind.test.')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Accept invitation' }));

    expect(router.post).toHaveBeenCalledWith('/agency_invitations/tok-123', {}, expect.any(Object));
  });

  it('does not promise a sign-in to someone already signed in as the invitee', () => {
    render({ state: 'accept', currentEmail: 'ada@northwind.test' });

    expect(screen.queryByText(/Accepting signs you in/)).not.toBeInTheDocument();
  });

  it('names both addresses for the wrong account, and logs out before coming back', async () => {
    render({ state: 'wrong_account', currentEmail: 'someone@else.test' });

    expect(screen.getByText('ada@northwind.test')).toBeInTheDocument();
    expect(screen.getByText('someone@else.test')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Log out and continue' }));

    expect(router.delete).toHaveBeenCalledWith('/logout', expect.objectContaining({ onFinish: expect.any(Function) }));
  });

  it('explains a dead link and offers the login', async () => {
    render({ state: 'expired', agencyName: null, invitedEmail: null });

    expect(screen.getByRole('heading', { name: 'Invitation link is no longer valid' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Go to login' }));

    expect(router.visit).toHaveBeenCalledWith('/login');
  });
});
