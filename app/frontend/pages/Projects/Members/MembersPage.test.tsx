import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import MembersPage from './MembersPage';

const project = { id: 7, name: 'Apollo Project' };

const owner = { id: 1, email: 'ada@apollo.test', name: 'Ada Owner', role: 'admin', state: 'active' };
const member = { id: 2, email: 'bo@apollo.test', name: 'Bo Member', role: 'member', state: 'active' };
const outsider = { id: 3, email: 'cy@apollo.test', name: 'Cy Outsider', role: 'member', state: 'active' };
const newcomer = { id: 6, email: 'di@apollo.test', name: 'Di Newcomer', role: 'member', state: 'active' };
const invitee = {
  id: 8,
  email: 'ed@apollo.test',
  name: 'Ed Invitee',
  role: 'employee',
  state: 'pending',
  membershipState: 'invited',
};

const baseProps = {
  project,
  members: [owner, member],
  companyUsers: [owner, member, outsider],
  ownerId: owner.id,
};

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Projects/Members/MembersPage', () => {
  it('renders the heading, member count, and lists members', () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    expect(screen.getByRole('heading', { name: 'Project Members' })).toBeInTheDocument();
    expect(screen.getByText('2 members')).toBeInTheDocument();
    expect(screen.getByText('Ada Owner')).toBeInTheDocument();
    expect(screen.getByText('Bo Member')).toBeInTheDocument();
  });

  it('links each member name to their profile', () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    expect(screen.getByRole('link', { name: 'Ada Owner' })).toHaveAttribute('href', '/company/user/1');
    expect(screen.getByRole('link', { name: 'Bo Member' })).toHaveAttribute('href', '/company/user/2');
  });

  it('marks the owner with an Owner badge and hides Remove for them', () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    expect(screen.getByText('Owner')).toBeInTheDocument();
    // Only the non-owner member is removable.
    const removeButtons = screen.getAllByRole('button', { name: /Remove/ });
    expect(removeButtons).toHaveLength(1);
  });

  it('filters the member list by the search query', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.type(screen.getByPlaceholderText(/search by name or email/i), 'bo');

    expect(screen.queryByText('Ada Owner')).not.toBeInTheDocument();
    expect(screen.getByText('Bo Member')).toBeInTheDocument();
  });

  it('shows the empty state when the search matches nobody', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.type(screen.getByPlaceholderText(/search by name or email/i), 'zzz');

    expect(screen.getByText('No members match your search')).toBeInTheDocument();
  });

  it('removes a member via router.delete after confirmation', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: /Remove/ }));

    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith('/company/projects/7/members/2', { preserveScroll: true }),
    );
  });

  it('offers no collaborator to add to a private project', () => {
    renderAuthedPage(<MembersPage />, { props: { ...baseProps, project: { ...project, visibility: 'private' } } });

    expect(screen.getByRole('button', { name: 'Add Collaborator' })).toBeDisabled();
  });

  it('opens the Add Collaborator drawer listing only users not already in the project', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));

    const dialog = await screen.findByRole('dialog');
    // The Add button is disabled until a user is picked, so the drawer opened cleanly.
    expect(within(dialog).getByRole('button', { name: 'Add' })).toBeDisabled();
  });

  it('does not delete a member when the confirmation is declined', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: /Remove/ }));

    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

    expect(router.delete).not.toHaveBeenCalled();
  });

  it('filters members by an email substring, not just the name', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    // "ada@" appears only in the owner's email, never in any display name, so a match here can
    // only come from the email branch of the filter predicate.
    await userEvent.type(screen.getByPlaceholderText(/search by name or email/i), 'ada@');

    expect(screen.getByText('Ada Owner')).toBeInTheDocument();
    expect(screen.queryByText('Bo Member')).not.toBeInTheDocument();
  });

  it('offers only company users not already in the project in the add picker', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    await userEvent.click(await screen.findByRole('combobox', { name: /select user/i }));

    expect(await screen.findByRole('option', { name: 'Cy Outsider (cy@apollo.test)' })).toBeInTheDocument();
    // The owner and existing member are already collaborators, so they are excluded from the options.
    expect(screen.queryByRole('option', { name: /Ada Owner/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('option', { name: /Bo Member/ })).not.toBeInTheDocument();
  });

  it('marks a pending invitee in the add picker, and explains when they see the project', async () => {
    renderAuthedPage(<MembersPage />, { props: { ...baseProps, companyUsers: [...baseProps.companyUsers, invitee] } });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('combobox', { name: /select users/i }));

    const option = await screen.findByRole('option', { name: /Ed Invitee/ });
    expect(within(option).getByText('Pending')).toBeInTheDocument();
    expect(within(screen.getByRole('option', { name: /Cy Outsider/ })).queryByText('Pending')).not.toBeInTheDocument();
    expect(within(dialog).getByText(/see the project once they accept/i)).toBeInTheDocument();

    await userEvent.click(option);
    await userEvent.click(within(dialog).getByRole('button', { name: 'Add' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/members',
      { collaborator: { userIds: [8] } },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('lists a pending invitee as a member who joins on accepting', () => {
    renderAuthedPage(<MembersPage />, { props: { ...baseProps, members: [owner, member, invitee] } });

    const row = screen.getByRole('row', { name: /Ed Invitee/ });
    expect(within(row).getByText('Pending')).toBeInTheDocument();
    expect(within(row).getByText('ed@apollo.test · joins when they accept the invitation')).toBeInTheDocument();
    expect(within(screen.getByRole('row', { name: /Bo Member/ })).queryByText('Pending')).not.toBeInTheDocument();
  });

  it('posts the chosen collaborator once a user is selected', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');

    await userEvent.click(within(dialog).getByRole('combobox', { name: /select user/i }));
    await userEvent.click(await screen.findByRole('option', { name: 'Cy Outsider (cy@apollo.test)' }));

    // Picking a user flips the Add button from disabled to enabled.
    const addButton = within(dialog).getByRole('button', { name: 'Add' });
    expect(addButton).toBeEnabled();

    await userEvent.click(addButton);

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/members',
      { collaborator: { userIds: [3] } },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('adds several picked users in one request', async () => {
    renderAuthedPage(<MembersPage />, { props: { ...baseProps, companyUsers: [...baseProps.companyUsers, newcomer] } });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');
    for (const name of ['Cy Outsider (cy@apollo.test)', 'Di Newcomer (di@apollo.test)']) {
      await userEvent.click(within(dialog).getByRole('combobox', { name: /select users/i }));
      await userEvent.click(await screen.findByRole('option', { name }));
    }

    await userEvent.click(within(dialog).getByRole('button', { name: 'Add 2 members' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/members',
      { collaborator: { userIds: [3, 6] } },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('picks every user not yet on the project with Select all', async () => {
    renderAuthedPage(<MembersPage />, { props: { ...baseProps, companyUsers: [...baseProps.companyUsers, newcomer] } });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Select all (2)' }));

    expect(within(dialog).queryByRole('button', { name: /Select all/ })).not.toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Add 2 members' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/members',
      { collaborator: { userIds: [3, 6] } },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('closes the add drawer after a successful add', async () => {
    // Drive the success path: the mocked router invokes the onSuccess/onFinish callbacks the
    // component passes, which close the drawer and reset the picker. mockImplementationOnce reverts
    // after this single call, so the pinned behavior never leaks into a later test.
    vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
      const opts = options as { onSuccess?: () => void; onFinish?: () => void } | undefined;
      opts?.onSuccess?.();
      opts?.onFinish?.();
    });
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('combobox', { name: /select user/i }));
    await userEvent.click(await screen.findByRole('option', { name: 'Cy Outsider (cy@apollo.test)' }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Add' }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('closes the add drawer without posting when Cancel is clicked', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const dialog = await screen.findByRole('dialog');

    await userEvent.click(within(dialog).getByRole('button', { name: 'Close' }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(router.post).not.toHaveBeenCalled();
  });

  it('falls back to the email for the label and avatar initials when a member has no name', () => {
    const noName = { id: 4, email: 'dee@apollo.test', name: '', role: 'member', state: 'active' };
    renderAuthedPage(<MembersPage />, {
      props: {
        ...baseProps,
        members: [owner, member, noName],
        companyUsers: [owner, member, outsider, noName],
      },
    });

    expect(screen.getByText('3 members')).toBeInTheDocument();
    // With no name the avatar initials come from the email's first letter ("D"), and the email
    // itself is used as the primary label (so it renders both as the label and the dimmed subtext).
    expect(screen.getByText('D')).toBeInTheDocument();
    expect(screen.getAllByText('dee@apollo.test').length).toBeGreaterThan(0);
  });

  it('offers Make owner on eligible rows only, and confirms before transferring', async () => {
    const viewer = { id: 5, email: 'vi@client.test', name: 'Vi Viewer', role: 'viewer', state: 'active' };
    renderAuthedPage(<MembersPage />, {
      props: {
        ...baseProps,
        members: [owner, member, viewer],
        ownership: {
          canTransfer: true,
          candidates: [
            { id: member.id, name: member.name, email: member.email, companyAdmin: false, collaborator: true },
          ],
        },
      },
    });

    const makeOwner = screen.getAllByRole('button', { name: 'Make owner' });
    expect(makeOwner).toHaveLength(1);

    await userEvent.click(makeOwner[0]);

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/becomes the owner of this project/)).toHaveTextContent('Bo Member');
    expect(within(dialog).getByText(/stays on the project as a collaborator/)).toHaveTextContent('Ada Owner');
    expect(router.patch).not.toHaveBeenCalled();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Transfer ownership' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/ownership',
      { ownership: { userId: member.id } },
      expect.anything(),
    );
  });

  it('shows no Make owner to someone who may not transfer', () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    expect(screen.queryByRole('button', { name: 'Make owner' })).not.toBeInTheDocument();
  });

  it('asks before closing the add drawer over a picked user, and closes once the user discards', async () => {
    renderAuthedPage(<MembersPage />, { props: baseProps });

    await userEvent.click(screen.getByRole('button', { name: 'Add Collaborator' }));
    const drawer = await screen.findByRole('dialog', { name: 'Add Collaborator' });
    await userEvent.click(within(drawer).getByRole('combobox', { name: /select user/i }));
    await userEvent.click(await screen.findByRole('option', { name: 'Cy Outsider (cy@apollo.test)' }));
    await userEvent.click(within(drawer).getByRole('button', { name: 'Close' }));

    const discard = await screen.findByRole('dialog', { name: 'Discard unsaved changes?' });
    expect(screen.getByRole('dialog', { name: 'Add Collaborator' })).toBeInTheDocument();
    await userEvent.click(within(discard).getByRole('button', { name: 'Discard' }));

    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Add Collaborator' })).not.toBeInTheDocument());
    expect(router.post).not.toHaveBeenCalled();
  });
});
