import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildActAsConsent, buildUserConnection } from 'test/factories/userConnection';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import ConnectionsPage from './Connections';

type PageProps = Parameters<typeof ConnectionsPage>[0];

const GOOGLE_PRESETS: PageProps['google']['presets'] = [
  { key: 'mail_read', label: 'Mail: read', description: 'Read messages.', writes: false },
  { key: 'calendar_read', label: 'Calendar: read', description: 'Read events.', writes: false },
  { key: 'mail_write', label: 'Mail: organise and draft', description: 'Also sends mail.', writes: true },
];

const buildGoogleCard = (overrides: Partial<PageProps['google']> = {}): PageProps['google'] => ({
  presets: GOOGLE_PRESETS,
  grantedPresets: [],
  grantedScopes: [],
  recentUse: [],
  ...overrides,
});

const renderPageWith = ({
  available = { github: true, gitlab: true, bitbucket: true, google: false },
  github = buildUserConnection(),
  gitlab = null,
  bitbucket = null,
  google = null,
  googleCard = buildGoogleCard(),
  consents = {},
}: {
  available?: Partial<PageProps['available']>;
  github?: PageProps['connections']['github'];
  gitlab?: PageProps['connections']['gitlab'];
  bitbucket?: PageProps['connections']['bitbucket'];
  google?: PageProps['connections']['google'];
  googleCard?: PageProps['google'];
  consents?: Partial<PageProps['consents']>;
} = {}) => {
  const props: PageProps = {
    available: { github: true, gitlab: true, bitbucket: true, google: false, ...available },
    connections: { github, gitlab, bitbucket, google },
    consents: {
      github: [buildActAsConsent()],
      gitlab: [buildActAsConsent({ provider: 'gitlab' })],
      bitbucket: [buildActAsConsent({ provider: 'bitbucket' })],
      google: [buildActAsConsent({ provider: 'google' })],
      ...consents,
    },
    google: googleCard,
  };
  return renderAuthedPage(<ConnectionsPage {...props} />, { props });
};

const submittedForm = () => {
  const submit = vi.spyOn(HTMLFormElement.prototype, 'submit').mockImplementation(() => {});
  return () => {
    expect(submit).toHaveBeenCalledTimes(1);
    const form = submit.mock.contexts[0] as HTMLFormElement;
    return { action: form.getAttribute('action'), data: new FormData(form) };
  };
};

const connectedGoogle = () => buildUserConnection({ provider: 'google', login: 'anna@acme.com', name: null });

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Profile Connected accounts tab', () => {
  it('offers Connect when no account is connected, and hides the project switches', () => {
    renderPageWith({ github: null });

    expect(screen.getByRole('button', { name: 'Connect GitHub' })).toBeInTheDocument();
    expect(screen.queryByRole('switch')).not.toBeInTheDocument();
  });

  it('says so when the installation has not configured the GitHub App', () => {
    renderPageWith({ github: null, available: { github: false } });

    expect(screen.queryByRole('button', { name: 'Connect GitHub' })).not.toBeInTheDocument();
    expect(screen.getByText(/has not configured the GitHub App/)).toBeInTheDocument();
  });

  it('offers GitLab next to GitHub, and says so when GitLab is not configured', () => {
    renderPageWith({ github: null, available: { gitlab: false } });

    expect(screen.getByRole('button', { name: 'Connect GitHub' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Connect GitLab' })).not.toBeInTheDocument();
    expect(screen.getByText(/has not configured GitLab/)).toBeInTheDocument();
  });

  it('shows a connected GitLab account with its own switches', () => {
    renderPageWith({
      github: null,
      gitlab: buildUserConnection({ provider: 'gitlab', login: 'lab-user', name: 'Lab User' }),
    });

    expect(screen.getByText(/@lab-user/)).toBeInTheDocument();
    expect(screen.getByText('What agents may do as you on GitLab')).toBeInTheDocument();
    expect(screen.getAllByRole('switch')).toHaveLength(2);
  });

  it('warns on the GitLab consents card that the token is not limited to the project, and not on GitHub', () => {
    renderPageWith({
      github: buildUserConnection(),
      gitlab: buildUserConnection({ provider: 'gitlab', login: 'lab-user' }),
    });

    expect(screen.getAllByText(/can do anything you can on GitLab/)).toHaveLength(1);
    expect(screen.queryByText(/can do anything you can on GitHub/)).not.toBeInTheDocument();
  });

  it('offers Connect Bitbucket when its OAuth client is configured', () => {
    renderPageWith({ github: null });

    expect(screen.getByRole('button', { name: 'Connect Bitbucket' })).toBeInTheDocument();
  });

  it('says so when the installation has not configured the Bitbucket OAuth client', () => {
    renderPageWith({ github: null, available: { bitbucket: false } });

    expect(screen.queryByRole('button', { name: 'Connect Bitbucket' })).not.toBeInTheDocument();
    expect(screen.getByText(/has not configured Bitbucket/)).toBeInTheDocument();
  });

  it('shows a connected Bitbucket account with its own switches and the commit-email warning', () => {
    renderPageWith({
      github: null,
      bitbucket: buildUserConnection({ provider: 'bitbucket', login: 'bb-user', name: 'Bee Bucket' }),
    });

    expect(screen.getByText(/@bb-user/)).toBeInTheDocument();
    expect(screen.getByText('What agents may do as you on Bitbucket')).toBeInTheDocument();
    expect(screen.getByText(/can do anything you can on Bitbucket/)).toBeInTheDocument();
    expect(screen.getByText(/primary confirmed Bitbucket email/)).toBeInTheDocument();
    expect(screen.getAllByRole('switch')).toHaveLength(2);
  });

  it('saves a Bitbucket switch against the bitbucket provider', async () => {
    const fetchSpy = answerFetch({ 'PATCH /profile/connections/bitbucket/act_as_consents/7': {} });
    renderPageWith({ github: null, bitbucket: buildUserConnection({ provider: 'bitbucket' }) });

    await userEvent.click(screen.getByRole('switch', { name: /Bitbucket: In my tasks — Acme/ }));

    await waitFor(() => expect(router.reload).toHaveBeenCalledWith({ only: ['consents'] }));
    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body))).toEqual({ inOwnTasks: true });
  });

  it('says on the disconnect confirmation that Bitbucket keeps the authorization listed', async () => {
    renderPageWith({ github: null, bitbucket: buildUserConnection({ provider: 'bitbucket' }) });

    await userEvent.click(screen.getByRole('button', { name: 'Disconnect Bitbucket' }));
    const dialog = await screen.findByRole('dialog');

    expect(within(dialog).getByText(/stays listed in your Atlassian account/)).toBeInTheDocument();
  });

  it('names the provider in the controls when both accounts are connected', async () => {
    const fetchSpy = answerFetch({ 'PATCH /profile/connections/gitlab/act_as_consents/7': {} });
    renderPageWith({
      github: buildUserConnection(),
      gitlab: buildUserConnection({ provider: 'gitlab', login: 'lab-user' }),
    });

    expect(screen.getByRole('button', { name: 'Disconnect GitHub' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Disconnect GitLab' })).toBeInTheDocument();
    expect(screen.getByRole('switch', { name: 'GitHub: In my tasks — Acme' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('switch', { name: 'GitLab: In my tasks — Acme' }));

    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(1));
    expect(String(fetchSpy.mock.calls[0][0])).toContain('/profile/connections/gitlab/');
  });

  it('saves a GitLab switch against the gitlab provider', async () => {
    const fetchSpy = answerFetch({ 'PATCH /profile/connections/gitlab/act_as_consents/7': {} });
    renderPageWith({ github: null, gitlab: buildUserConnection({ provider: 'gitlab' }) });

    await userEvent.click(screen.getByRole('switch', { name: /GitLab: In tasks that aren't mine — Acme/ }));

    await waitFor(() => expect(router.reload).toHaveBeenCalledWith({ only: ['consents'] }));
    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body))).toEqual({ inOthersTasks: true });
  });

  it('shows the connected account with a Disconnect button and two switches per project', () => {
    renderPageWith();

    expect(screen.getByText('Connected')).toBeInTheDocument();
    expect(screen.getByText(/@octo-user/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Disconnect GitHub' })).toBeInTheDocument();
    expect(screen.getAllByRole('switch')).toHaveLength(2);
  });

  it('offers Reconnect when the connection needs it', () => {
    renderPageWith({ github: buildUserConnection({ status: 'needs_reconnect' }) });

    expect(screen.getByText('Needs reconnect')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Reconnect GitHub' })).toBeInTheDocument();
  });

  it('saves a switch with a PATCH and reloads the consents', async () => {
    const fetchSpy = answerFetch({ 'PATCH /profile/connections/github/act_as_consents/7': {} });
    renderPageWith();

    await userEvent.click(screen.getByRole('switch', { name: /GitHub: In my tasks — Acme/ }));

    await waitFor(() => expect(router.reload).toHaveBeenCalledWith({ only: ['consents'] }));
    const [, init] = fetchSpy.mock.calls[0];
    expect(init?.method).toBe('PATCH');
    expect(JSON.parse(String(init?.body))).toEqual({ inOwnTasks: true });
  });

  it('asks for confirmation before disconnecting', async () => {
    renderPageWith();

    await userEvent.click(screen.getByRole('button', { name: 'Disconnect GitHub' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));

    expect(router.delete).toHaveBeenCalledWith('/profile/connections/github');
  });

  describe('Google', () => {
    it('says a company admin sets it up when the company has not', () => {
      renderPageWith();

      expect(screen.queryByRole('button', { name: 'Connect Google' })).not.toBeInTheDocument();
      expect(screen.getByText(/A company admin does that in Company settings → Google Workspace/)).toBeInTheDocument();
    });

    it('connects with the permissions picked, the read ones picked to begin with', async () => {
      const form = submittedForm();
      renderPageWith({ available: { google: true } });

      expect(screen.getByRole('checkbox', { name: /Mail: read/ })).toBeChecked();
      expect(screen.getByRole('checkbox', { name: /Mail: organise and draft/ })).not.toBeChecked();
      expect(screen.getByText('Can send mail')).toBeInTheDocument();

      await userEvent.click(screen.getByRole('checkbox', { name: /Calendar: read/ }));
      await userEvent.click(screen.getByRole('button', { name: 'Connect Google' }));

      const { action, data } = form();
      expect(action).toBe('/oauth/google/authorize');
      expect(data.get('owner_type')).toBe('User');
      expect(data.getAll('presets[]')).toEqual(['mail_read']);
    });

    it('cannot connect with nothing picked', async () => {
      renderPageWith({ available: { google: true } });

      await userEvent.click(screen.getByRole('checkbox', { name: /Mail: read/ }));
      await userEvent.click(screen.getByRole('checkbox', { name: /Calendar: read/ }));

      expect(screen.getByRole('button', { name: 'Connect Google' })).toBeDisabled();
    });

    it('shows the connected account and what it was granted, with one switch per project', () => {
      renderPageWith({
        github: null,
        available: { google: true },
        google: connectedGoogle(),
        googleCard: buildGoogleCard({ grantedPresets: ['mail_read'], grantedScopes: ['gmail.readonly'] }),
      });

      expect(screen.getByText('anna@acme.com')).toBeInTheDocument();
      expect(screen.getByText('Agents may: Mail: read')).toBeInTheDocument();
      expect(screen.getByRole('switch', { name: 'Google: In my tasks — Acme' })).toBeInTheDocument();
      expect(screen.queryByRole('switch', { name: /Google: In tasks that aren't mine/ })).not.toBeInTheDocument();
      expect(screen.getByText(/A run can be yours without you starting it/)).toBeInTheDocument();
    });

    it('adds permissions to the ones already granted', async () => {
      const form = submittedForm();
      renderPageWith({
        github: null,
        available: { google: true },
        google: connectedGoogle(),
        googleCard: buildGoogleCard({ grantedPresets: ['mail_read', 'calendar_read'] }),
      });

      await userEvent.click(screen.getByRole('button', { name: 'Add permissions' }));
      expect(screen.getByRole('checkbox', { name: /Mail: read/ })).toBeDisabled();
      expect(screen.getByRole('button', { name: 'Continue to Google' })).toBeDisabled();

      await userEvent.click(screen.getByRole('checkbox', { name: /Mail: organise and draft/ }));
      await userEvent.click(screen.getByRole('button', { name: 'Continue to Google' }));

      expect(form().data.getAll('presets[]')).toEqual(['mail_read', 'calendar_read', 'mail_write']);
    });

    it('lists every time an agent took the token', () => {
      renderPageWith({
        github: null,
        available: { google: true },
        google: connectedGoogle(),
        googleCard: buildGoogleCard({
          recentUse: [
            {
              at: '2026-12-12T09:00:00Z',
              projectName: 'Sales',
              workflowName: 'Meeting prep',
              stepName: 'Read calendar',
              runId: 42,
              sessionId: 9,
            },
          ],
        }),
      });

      const row = screen.getByRole('row', { name: /Sales/ });
      expect(within(row).getByText('Meeting prep')).toBeInTheDocument();
      expect(within(row).getByText('#42')).toBeInTheDocument();
    });

    it('says when no agent has used it yet', () => {
      renderPageWith({ github: null, available: { google: true }, google: connectedGoogle() });

      expect(screen.getByText('No agent has used your Google account yet.')).toBeInTheDocument();
    });

    it('disconnects after confirmation', async () => {
      renderPageWith({ github: null, available: { google: true }, google: connectedGoogle() });

      await userEvent.click(screen.getByRole('button', { name: 'Disconnect Google' }));
      const dialog = await screen.findByRole('dialog');
      expect(within(dialog).getByText(/revoked at Google/)).toBeInTheDocument();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));

      expect(router.delete).toHaveBeenCalledWith('/profile/connections/google');
    });
  });
});
