import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import type { AgentCredential, CurrentUser } from '@/types/generated';
import { FakeWebSocket, installFakeWebSocket } from 'test/fakeWebSocket';
import { answerFetch } from 'test/fetchStub';
import { makeFormStub, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { companyMembershipPath } from 'shared/routes';

import ProfilePage from './Show';

const acmeCompany = {
  id: 9,
  name: 'Acme Robotics',
  slug: 'acme-robotics',
  emailDomain: 'acme.test',
  logoUrl: null,
  primaryColor: null,
  secondaryColor: null,
};

const buildProfile = (overrides: Partial<CurrentUser> = {}): CurrentUser => ({
  id: 42,
  email: 'maria@acme.test',
  name: 'Maria Sokolova',
  state: 'active',
  createdAt: '2026-01-01T00:00:00Z',
  updatedAt: '2026-01-01T00:00:00Z',
  position: null,
  preferredAgentLanguage: 'en',
  selectedAgents: [],
  onboardingState: 'completed',
  onboardingCompletedAt: '2026-01-01T00:00:00Z',
  defaultAgentRuntime: null,
  configuredAgents: [],
  needsAgentSetup: false,
  agentCredentials: [],
  shareActiveSessions: false,
  shareCompletedSessions: true,
  excludeFromTeams: false,
  dashboardViewer: false,
  sessionView: 'chat',
  currentRole: 'admin',
  currentCompany: acmeCompany,
  memberships: [
    { id: 5, role: 'admin', state: 'active', company: acmeCompany, agencyId: null, pinnedAt: null, lastOpenedAt: null },
  ],
  productTour: null,
  agencies: [],
  ...overrides,
});

const buildCredential = (overrides: Partial<AgentCredential> = {}): AgentCredential => ({
  id: 100,
  agentType: 'claude_code',
  configKeys: [],
  defaultModel: null,
  lastUsedAt: null,
  expiresAt: null,
  loginExpiresAt: null,
  signedInAt: null,
  connectionStatus: 'active',
  refreshError: null,
  reauthRequired: false,
  launchable: true,
  quotaExhaustedUntil: null,
  createdAt: '2026-01-02T00:00:00Z',
  updatedAt: '2026-01-02T00:00:00Z',
  ...overrides,
});

const baseProps = (profile: CurrentUser) => ({
  profile,
  languageOptions: ['en', 'es'],
  agentModels: [],
});

// A pinned useForm() stub leaks to EVERY useForm() in the tree, including the sidebar's
// CreateProjectModal which reads data.name/data.description. So seed a superset shape that
// satisfies both ProfilePage (data.profile.*) and CreateProjectModal (data.name/description).
const pinForm = (name: string, preferredAgentLanguage = 'en') => {
  const form = makeFormStub({
    profile: {
      name,
      preferredAgentLanguage,
      shareActiveSessions: false,
      shareCompletedSessions: true,
      excludeFromTeams: false,
      sessionView: 'chat',
    },
    name: '',
    description: '',
  });
  form.isDirty = true;
  return form;
};

afterEach(() => {
  vi.restoreAllMocks();
});

const openDetails = async (agentName: string) => {
  await userEvent.click(screen.getByRole('button', { name: `Connection details for ${agentName}` }));
  return screen.findByRole('dialog');
};

// The page reads the AWS connection when it mounts; the auth modal starts a session and polls it.
const authSession = { data: { id: 1, state: 'starting' } };
const profileFetch = (extra: Record<string, unknown> = {}) =>
  answerFetch({ 'GET /api/v1/cloud/aws_connection': { connected: false, reason: null }, ...extra });
const authSessionFetch = () =>
  profileFetch({ 'POST /api/v1/terminal_sessions': authSession, 'GET /api/v1/terminal_sessions/1': authSession });

describe('Profile/Show', () => {
  beforeEach(() => {
    profileFetch();
  });

  it('renders the profile heading, email and company name from seeded props', () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByRole('heading', { name: 'My Profile' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Personal Information' })).toBeInTheDocument();
    expect(screen.getByText('maria@acme.test')).toBeInTheDocument();
    // The company name appears twice on purpose: the scope banner under the
    // title ("Settings for Acme Robotics") and the Companies card. Both matter —
    // the banner is what stops the page reading as one shared set of agents.
    expect(screen.getAllByText('Acme Robotics').length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText(/Your agents and agent language are set per company/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save Changes' })).toBeInTheDocument();
  });

  it("says the logins are the agency's to someone who works in the company through an agency", () => {
    const profile = buildProfile({
      memberships: [
        {
          id: 5,
          role: 'employee',
          state: 'active',
          company: acmeCompany,
          agencyId: 3,
          pinnedAt: null,
          lastOpenedAt: null,
        },
      ],
      agencies: [{ id: 3, slug: 'northwind', name: 'Northwind Partners', role: 'member' }],
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText(/serves every client of Northwind Partners/)).toBeInTheDocument();
    expect(screen.queryByText(/never shared with your other companies/)).not.toBeInTheDocument();
  });

  it('offers no way to leave a company the person is in through an agency, and names the agency', () => {
    const profile = buildProfile({
      memberships: [
        {
          id: 5,
          role: 'admin',
          state: 'active',
          company: acmeCompany,
          agencyId: 3,
          pinnedAt: null,
          lastOpenedAt: null,
        },
      ],
      agencies: [{ id: 3, slug: 'northwind', name: 'Northwind Partners', role: 'member' }],
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByRole('button', { name: 'Leave Acme Robotics' })).not.toBeInTheDocument();
    expect(screen.getByRole('img', { name: 'Through Northwind Partners' })).toBeInTheDocument();
  });

  it('shows the no-credentials empty state for the default agent runtime when none are configured', () => {
    const profile = buildProfile({ agentCredentials: [], configuredAgents: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(
      screen.getByText('No agent credentials configured. Authenticate an agent under Agent Runtimes to run workflows.'),
    ).toBeInTheDocument();
    expect(screen.getByText('Connect a runtime to run workflow steps')).toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: /^Connect / }).length).toBeGreaterThan(0);
  });

  it('disables Save and never submits when the display name is too short to be valid', async () => {
    const form = pinForm('a'); // length 1 -> isFormValid is false
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    const save = screen.getByRole('button', { name: 'Save Changes' });
    expect(save).toBeDisabled();

    await userEvent.click(save);
    expect(form.patch).not.toHaveBeenCalled();
  });

  it('submits the profile form to /profile when the data is valid and dirty', async () => {
    const form = pinForm('Maria Sokolova');
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    await userEvent.click(screen.getByRole('button', { name: 'Save Changes' }));

    expect(form.patch).toHaveBeenCalledWith('/profile', expect.objectContaining({ preserveScroll: true }));
  });

  it('disconnects a runtime via router.delete after the user confirms the prompt', async () => {
    const credential = buildCredential({ id: 777, agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Connected')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Disconnect Claude Code' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText('Disconnect Claude Code?')).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith(
        '/profile/destroy_credential',
        expect.objectContaining({ data: { agentCredentialId: 777 } }),
      ),
    );
  });

  it('signs out every other browser after the user confirms, and offers nothing when there is none', async () => {
    const profile = buildProfile();
    const { unmount } = renderAuthedPage(<ProfilePage {...baseProps(profile)} otherSessionsCount={0} />, {
      props: baseProps(profile),
    });
    expect(screen.getByRole('button', { name: /Sign out everywhere else/ })).toBeDisabled();
    unmount();

    renderAuthedPage(<ProfilePage {...baseProps(profile)} otherSessionsCount={2} />, { props: baseProps(profile) });
    expect(screen.getByText('You are also signed in on 2 other browsers.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: /Sign out everywhere else/ }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Sign out' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith(
        '/profile/sign_out_other_sessions',
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  it('offers Claude Design in the runtime details for a Claude credential with a claude.ai OAuth token', async () => {
    const credential = buildCredential({ agentType: 'claude_code', configKeys: ['claudeAiOauth'] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByText('Claude Design')).not.toBeInTheDocument();
    const details = within(await openDetails('Claude Code'));

    expect(details.getByText('Claude Design')).toBeInTheDocument();
    expect(details.getByRole('button', { name: 'Connect' })).toBeInTheDocument();
  });

  it('shows the runtime details on a mouse hover and hides them when the pointer leaves', async () => {
    const credential = buildCredential({ agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });
    const trigger = screen.getByRole('button', { name: 'Connection details for Claude Code' });

    await userEvent.hover(trigger);

    expect(await screen.findByRole('dialog')).toHaveTextContent('Run order');
    await userEvent.unhover(trigger);
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('does not pin the runtime details on a mouse click: they follow the pointer', async () => {
    const credential = buildCredential({ agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });
    const trigger = screen.getByRole('button', { name: 'Connection details for Claude Code' });

    await userEvent.click(trigger);
    expect(await screen.findByRole('dialog')).toBeInTheDocument();
    await userEvent.unhover(trigger);

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('opens the runtime details on a tap and keeps them open until the next tap', async () => {
    const credential = buildCredential({ agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });
    const trigger = screen.getByRole('button', { name: 'Connection details for Claude Code' });

    await userEvent.pointer({ keys: '[TouchA]', target: trigger });
    expect(await screen.findByRole('dialog')).toHaveTextContent('Run order');

    await userEvent.pointer({ keys: '[TouchA]', target: trigger });
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
  });

  it('offers Reconnect, and says Claude Design is connected, once a designOauth block exists', async () => {
    const credential = buildCredential({ agentType: 'claude_code', configKeys: ['claudeAiOauth', 'designOauth'] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const details = within(await openDetails('Claude Code'));

    expect(details.getByRole('button', { name: 'Reconnect' })).toBeInTheDocument();
    expect(details.getByText('Connected')).toBeInTheDocument();
  });

  it('offers Claude Design for a Console (managed-key) Claude credential too', async () => {
    // /design-login layers on either base — claude.ai OR the platform.claude.com key.
    const credential = buildCredential({ agentType: 'claude_code', configKeys: ['primaryApiKey'] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const details = within(await openDetails('Claude Code'));

    expect(details.getByRole('button', { name: 'Connect' })).toBeInTheDocument();
  });

  it('offers Claude Design for a Claude Platform login', async () => {
    const credential = buildCredential({ agentType: 'claude_code', configKeys: ['platformOauth', 'platformProfile'] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const details = within(await openDetails('Claude Code'));

    expect(details.getByRole('button', { name: 'Connect' })).toBeInTheDocument();
  });

  it('offers no Claude Design for a Claude credential with no base login at all', async () => {
    const credential = buildCredential({ agentType: 'claude_code', configKeys: [] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const details = within(await openDetails('Claude Code'));

    expect(details.queryByText('Claude Design')).not.toBeInTheDocument();
  });

  describe('reordering runtimes', () => {
    const renderTwoRuntimes = () => {
      const claude = buildCredential({ id: 100, agentType: 'claude_code' });
      const cursor = buildCredential({ id: 200, agentType: 'cursor_cli' });
      const profile = buildProfile({
        configuredAgents: ['claude_code', 'cursor_cli'],
        agentCredentials: [claude, cursor],
        defaultAgentRuntime: 'claude_code',
      });
      renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });
    };

    const moveCursorUp = async () => {
      screen.getByRole('button', { name: 'Reorder Cursor CLI' }).focus();
      await userEvent.keyboard(' ');
      await userEvent.keyboard('{ArrowUp}');
      await userEvent.keyboard(' ');
    };

    it('saves the whole order with one PATCH when a runtime is moved up', async () => {
      renderTwoRuntimes();

      await moveCursorUp();

      await waitFor(() =>
        expect(router.patch).toHaveBeenCalledWith(
          '/profile',
          { profile: { runtimeOrder: ['cursor_cli', 'claude_code'] } },
          expect.objectContaining({ preserveScroll: true }),
        ),
      );
    });

    it('says the order is saved, then stops saying it', async () => {
      vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
        options?.onSuccess?.({} as never);
        options?.onFinish?.({} as never);
      });
      renderTwoRuntimes();

      await moveCursorUp();

      expect(await screen.findByText('Order saved')).toBeInTheDocument();
      await waitFor(() => expect(screen.queryByText('Order saved')).not.toBeInTheDocument(), { timeout: 3000 });
    });

    it('says the order could not be saved when the server refuses it', async () => {
      vi.mocked(router.patch).mockImplementationOnce((_url, _data, options) => {
        options?.onError?.({});
        options?.onFinish?.({} as never);
      });
      renderTwoRuntimes();

      await moveCursorUp();

      expect(await screen.findByText('Failed to save the order')).toBeInTheDocument();
      expect(screen.queryByText('Order saved')).not.toBeInTheDocument();
    });
  });

  it('opens the Design login from the runtime details', async () => {
    authSessionFetch();
    const credential = buildCredential({ agentType: 'claude_code', configKeys: ['claudeAiOauth'] });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const details = within(await openDetails('Claude Code'));
    await userEvent.click(details.getByRole('button', { name: 'Connect' }));

    expect(await screen.findByText('Connect Design for Claude Code')).toBeInTheDocument();
  });

  it('shows an "Expiring soon" badge for an agent credential nearing token expiry', () => {
    const credential = buildCredential({ agentType: 'claude_code', connectionStatus: 'expiring' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Expiring soon')).toBeInTheDocument();
    expect(screen.queryByText('Connected')).not.toBeInTheDocument();
  });

  it('says a sign-in is needed in plain words and keeps the vendor error behind the details', async () => {
    const credential = buildCredential({
      agentType: 'claude_code',
      connectionStatus: 'error',
      refreshError: 'claudeAiOauth invalid_grant — reconnection required',
      reauthRequired: true,
    });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Sign-in required')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Sign in again' })).toBeInTheDocument();
    expect(screen.queryByText('Connected')).not.toBeInTheDocument();
    expect(screen.queryByText(/invalid_grant/)).not.toBeInTheDocument();

    const details = within(await openDetails('Claude Code'));

    expect(details.getByText(/^Anthropic rejected the saved sign-in\./)).toBeInTheDocument();
    expect(details.getByText('claudeAiOauth invalid_grant — reconnection required')).toBeInTheDocument();
  });

  it('does NOT disconnect a runtime when the user cancels the confirm prompt', async () => {
    const credential = buildCredential({ id: 888, agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Disconnect Claude Code' }));

    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

    expect(router.delete).not.toHaveBeenCalled();
  });

  it('shows the Platform Administrator label for a super_admin with no memberships', () => {
    const profile = buildProfile({ currentRole: 'super_admin', currentCompany: null, memberships: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Platform Administrator')).toBeInTheDocument();
  });

  it('shows a monogram tile with the company initials on a membership row', () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('AR')).toBeInTheDocument();
  });

  it('leaves a company via the shared confirm modal after the user confirms', async () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Leave Acme Robotics' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText(/Are you sure you want to leave Acme Robotics/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Leave company' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith(
        companyMembershipPath(5),
        expect.objectContaining({ preserveScroll: true }),
      ),
    );
  });

  it('leaving a company where you own projects asks who takes them over first', async () => {
    const profile = buildProfile();
    const props = {
      ...baseProps(profile),
      projectHandovers: [
        {
          membershipId: 5,
          projects: [{ id: 10, name: 'Gateway', ownerId: profile.id }],
          candidates: [{ id: 99, name: 'Grace Hopper', email: 'grace@example.com', companyAdmin: true }],
          heirIds: [99],
        },
      ],
    };
    renderAuthedPage(<ProfilePage {...props} />, { props });

    await userEvent.click(screen.getByRole('button', { name: 'Leave Acme Robotics' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText('You own 1 project here. Choose who takes it over first.')).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Transfer and leave' }));

    expect(router.delete).toHaveBeenCalledWith(
      companyMembershipPath(5),
      expect.objectContaining({ data: { handover: [{ projectId: 10, userId: 99 }] } }),
    );
  });

  it('does NOT leave a company when the confirm modal is cancelled', async () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Leave Acme Robotics' }));

    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));

    expect(router.delete).not.toHaveBeenCalled();
  });

  it('renders the Employee role badge on an employee membership row', () => {
    const profile = buildProfile({
      currentRole: 'employee',
      memberships: [
        {
          id: 5,
          role: 'employee',
          state: 'active',
          company: acmeCompany,
          agencyId: null,
          pinnedAt: null,
          lastOpenedAt: null,
        },
      ],
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Employee')).toBeInTheDocument();
  });

  it('shows the no-memberships empty state when the profile belongs to no company', () => {
    const profile = buildProfile({ currentRole: 'employee', currentCompany: null, memberships: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('No company memberships')).toBeInTheDocument();
  });

  it('lists all five available agent runtimes with their names and descriptions', () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Claude Code')).toBeInTheDocument();
    expect(screen.getByText('Cursor CLI')).toBeInTheDocument();
    expect(screen.getByText('OpenAI Codex')).toBeInTheDocument();
    expect(screen.getByText('Gemini CLI')).toBeInTheDocument();
    expect(screen.getByText('Grok')).toBeInTheDocument();
    expect(screen.getByText("Anthropic's AI coding assistant with deep reasoning capabilities")).toBeInTheDocument();
  });

  it('shows the Default Models rows when credentials exist', () => {
    const credential = buildCredential({ id: 100, agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByRole('heading', { name: 'Agent Defaults' })).toBeInTheDocument();
    expect(
      screen.queryByText(
        'No agent credentials configured. Authenticate an agent under Agent Runtimes to run workflows.',
      ),
    ).not.toBeInTheDocument();

    // Default Models renders with one labelled row per credential.
    expect(screen.getByText('Default Models')).toBeInTheDocument();
    // The per-credential model row shows the agent's display name (in addition to the runtime card).
    expect(screen.getAllByText('Claude Code').length).toBeGreaterThan(1);
  });

  it('lists connected agents first, in the order steps try them, and says which one runs first', () => {
    const cursor = buildCredential({ id: 200, agentType: 'cursor_cli' });
    const claude = buildCredential({ id: 100, agentType: 'claude_code' });
    const profile = buildProfile({
      configuredAgents: ['cursor_cli', 'claude_code'],
      agentCredentials: [cursor, claude],
      defaultAgentRuntime: 'cursor_cli',
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    const handles = screen.getAllByRole('button', { name: /^Reorder / });
    expect(handles.map((h) => h.getAttribute('aria-label'))).toEqual(['Reorder Cursor CLI', 'Reorder Claude Code']);
    expect(screen.getAllByText('Runs first')).toHaveLength(1);
    expect(screen.getByText('2 connected')).toBeInTheDocument();
    expect(screen.getByText('Not connected')).toBeInTheDocument();
    expect(screen.getByText(/^Flow tries runtimes top to bottom\./)).toBeInTheDocument();
  });

  it('shows a runtime on a usage limit as such, says when it is back, and still lets the user sign in', async () => {
    const claude = buildCredential({
      id: 100,
      agentType: 'claude_code',
      quotaExhaustedUntil: '2026-12-07T14:00:00Z',
      launchable: false,
    });
    const cursor = buildCredential({ id: 200, agentType: 'cursor_cli' });
    const profile = buildProfile({
      configuredAgents: ['claude_code', 'cursor_cli'],
      agentCredentials: [claude, cursor],
      defaultAgentRuntime: 'cursor_cli',
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Limit reached')).toBeInTheDocument();
    expect(screen.queryByText('Sign-in required')).not.toBeInTheDocument();
    expect(screen.getByText(/skipped, so steps start on/)).toHaveTextContent(
      'Claude Code is skipped, so steps start on Cursor CLI. It is back in your order when the limit resets.',
    );

    const details = within(await openDetails('Claude Code'));

    expect(details.getByRole('button', { name: 'Sign in again' })).toBeInTheDocument();
  });

  it('keeps a working login connected though the server cannot renew it by itself', () => {
    const gemini = buildCredential({ id: 500, agentType: 'gemini_cli', reauthRequired: true });
    const profile = buildProfile({ configuredAgents: ['gemini_cli'], agentCredentials: [gemini] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Connected')).toBeInTheDocument();
    expect(screen.queryByText('Sign-in required')).not.toBeInTheDocument();
  });

  it('explains the fallback rules on request', async () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByText(/always use that runtime/)).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'How it works' }));

    expect(screen.getByText('Steps that pick a specific runtime always use that runtime.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Hide' }));
    expect(screen.queryByText(/always use that runtime/)).not.toBeInTheDocument();
  });

  it('says why a runtime is skipped and which one steps start on instead', () => {
    const claude = buildCredential({ id: 100, agentType: 'claude_code', quotaExhaustedUntil: '2026-12-07T14:00:00Z' });
    const codex = buildCredential({ id: 300, agentType: 'codex', launchable: false });
    const cursor = buildCredential({ id: 200, agentType: 'cursor_cli' });
    const profile = buildProfile({
      configuredAgents: ['claude_code', 'codex', 'cursor_cli'],
      agentCredentials: [claude, codex, cursor],
      defaultAgentRuntime: 'cursor_cli',
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Limit reached')).toBeInTheDocument();
    expect(screen.getByText('Sign-in required')).toBeInTheDocument();
    expect(screen.getByText(/^Skipped · limit resets /)).toBeInTheDocument();
    expect(screen.getByText('Skipped · sign-in no longer works')).toBeInTheDocument();
    expect(screen.getByText(/skipped, so steps start on/)).toHaveTextContent(
      'Claude Code and OpenAI Codex are skipped, so steps start on Cursor CLI.',
    );
  });

  it('hides the Default Models card when there are no credentials', () => {
    const profile = buildProfile({ agentCredentials: [], configuredAgents: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByText('Default Models')).not.toBeInTheDocument();
  });

  it('says when a connected runtime was last used, in relative terms', () => {
    const credential = buildCredential({
      id: 200,
      agentType: 'cursor_cli',
      lastUsedAt: new Date().toISOString(),
    });
    const profile = buildProfile({ configuredAgents: ['cursor_cli'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Connected')).toBeInTheDocument();
    expect(screen.getByText('Last used today')).toBeInTheDocument();
  });

  // A subscription token lives 8 hours, so a date alone never changed after a re-login and
  // users kept signing in again to make it move.
  it('says how long the login itself has left once it is about to lapse', async () => {
    const inEighteenMinutes = new Date(Date.now() + 18 * 60 * 1000).toISOString();
    const credential = buildCredential({
      connectionStatus: 'expiring',
      signedInAt: '2026-09-28T17:40:00Z',
      loginExpiresAt: inEighteenMinutes,
    });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('Expiring soon')).toBeInTheDocument();
    expect(screen.getByText(/^Sign-in expires in 1[78] min$/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Renew' })).toBeInTheDocument();

    const details = within(await openDetails('Claude Code'));

    expect(details.getByText('Signed in')).toBeInTheDocument();
    expect(details.queryByText('Configured')).not.toBeInTheDocument();
  });

  it('offers Connect, and no sign-in button, for a runtime that has no credential', () => {
    const credential = buildCredential({ id: 300, agentType: 'claude_code' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByRole('button', { name: 'Sign in again' })).not.toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: /^Connect / })).toHaveLength(8);
  });

  it('shows the session visibility switches in the state the profile reports', () => {
    const profile = buildProfile({ shareActiveSessions: true, shareCompletedSessions: false });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByRole('switch', { name: /Show my active sessions/ })).toBeChecked();
    expect(screen.getByRole('switch', { name: /Show my finished sessions/ })).not.toBeChecked();
  });

  it('records a flipped visibility switch on the form', async () => {
    const profile = buildProfile();
    const form = pinForm('Maria Sokolova');
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    await userEvent.click(screen.getByRole('switch', { name: /Show my active sessions/ }));

    expect(form.setData).toHaveBeenCalledWith('profile', expect.objectContaining({ shareActiveSessions: true }));
  });

  it('shows how the person runs sessions and records a change on the form', async () => {
    const profile = buildProfile({ sessionView: 'terminal' });
    const form = makeFormStub({
      profile: {
        name: 'Maria Sokolova',
        preferredAgentLanguage: 'en',
        shareActiveSessions: false,
        shareCompletedSessions: true,
        excludeFromTeams: false,
        sessionView: 'terminal',
      },
      name: '',
      description: '',
    });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    const views = screen.getByRole('radiogroup', { name: 'Session interface' });
    expect(within(views).getByRole('radio', { name: 'Terminal' })).toBeChecked();
    await userEvent.click(within(views).getByRole('radio', { name: 'Chat' }));

    expect(form.setData).toHaveBeenCalledWith('profile', expect.objectContaining({ sessionView: 'chat' }));
  });

  it('shows the team opt-out in the state the profile reports and records a flip on the form', async () => {
    const profile = buildProfile({ excludeFromTeams: false });
    const form = pinForm('Maria Sokolova');
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    const optOut = screen.getByRole('switch', { name: /Don't let anyone add me to a team/ });
    expect(optOut).not.toBeChecked();
    await userEvent.click(optOut);

    expect(form.setData).toHaveBeenCalledWith('profile', expect.objectContaining({ excludeFromTeams: true }));
  });

  it('lists the teams the user is in and leaves one after confirmation', async () => {
    const profile = buildProfile();
    const props = {
      ...baseProps(profile),
      projectTeams: [{ id: 11, name: 'Planner', projectId: 7, projectName: 'Apollo Project' }],
    };
    renderAuthedPage(<ProfilePage {...props} />, { props });

    expect(screen.getByText('Planner')).toBeInTheDocument();
    expect(screen.getByText('Apollo Project')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Leave Planner' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Leave' }));

    await waitFor(() =>
      expect(router.delete).toHaveBeenCalledWith('/company/projects/7/teams/11/leave', { preserveScroll: true }),
    );
  });

  it('says so when the user is in no team', () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByText('You are not in any team.')).toBeInTheDocument();
  });

  it('keeps Save disabled when the form is not dirty even though data is valid', () => {
    // pinForm sets isDirty=true; here we want a clean (non-dirty) but valid form.
    const form = makeFormStub({
      profile: {
        name: 'Maria Sokolova',
        preferredAgentLanguage: 'en',
        shareActiveSessions: false,
        shareCompletedSessions: true,
        excludeFromTeams: false,
        sessionView: 'chat',
      },
      name: '',
      description: '',
    });
    form.isDirty = false;
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    expect(screen.getByRole('button', { name: 'Save Changes' })).toBeDisabled();
  });

  it('renders Account and Usage tabs and navigates to the usage page when Usage is clicked', async () => {
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.getByRole('tab', { name: 'Account' })).toBeInTheDocument();
    const usageTab = screen.getByRole('tab', { name: 'Usage' });
    expect(usageTab).toBeInTheDocument();

    await userEvent.click(usageTab);
    expect(router.visit).toHaveBeenCalledWith('/profile/usage');
  });

  it('surfaces a server-side validation error on the display name field', () => {
    const form = pinForm('Maria Sokolova');
    form.errors = { 'profile.name': 'has already been taken' };
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    expect(screen.getByText('has already been taken')).toBeInTheDocument();
  });

  it('shows a client-side length error and does NOT submit when the display name exceeds 100 chars', async () => {
    // isFormValid only checks length >= 2, so the button is enabled for a too-long name; the zod
    // schema (max 100) then rejects it on submit, populating clientErrors and skipping the patch.
    const longName = 'a'.repeat(101);
    const form = pinForm(longName);
    const profile = buildProfile();
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile), form });

    const save = screen.getByRole('button', { name: 'Save Changes' });
    expect(save).toBeEnabled();

    await userEvent.click(save);

    expect(screen.getByText('Name must be less than 100 characters')).toBeInTheDocument();
    expect(form.patch).not.toHaveBeenCalled();
  });

  it('puts the chosen default model for a credential when a model is selected', async () => {
    const credential = buildCredential({ id: 100, agentType: 'claude_code' }); // defaultModel null -> empty select
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    const props = {
      ...baseProps(profile),
      agentModels: [
        {
          agentType: 'claude_code',
          models: [
            { modelId: 'claude-sonnet-4-5', displayName: 'Claude Sonnet 4.5', description: 'Balanced' },
            { modelId: 'claude-opus-4', displayName: 'Claude Opus 4', description: 'Deep reasoning' },
          ],
        },
      ],
    };
    renderAuthedPage(<ProfilePage {...props} />, { props });

    // Default Models has one row (one credential) -> a single combobox to disambiguate,
    // scoped to the section following the "Default Models" label.
    const modelsSection = screen.getByText('Default Models').parentElement as HTMLElement;
    const select = within(modelsSection).getByRole('combobox');
    await userEvent.click(select);
    await userEvent.click(await screen.findByRole('option', { name: 'Claude Sonnet 4.5' }));

    expect(router.put).toHaveBeenCalledWith(
      '/profile/update_default_model',
      { agentCredentialId: 100, defaultModel: 'claude-sonnet-4-5' },
      expect.objectContaining({ preserveScroll: true, preserveState: true }),
    );
  });

  it('keeps a saved default model visible when the fetched list does not contain it', async () => {
    // A pin chosen before the model left the catalogue (or a Bedrock ARN) is not in
    // agentModels. Mantine shows a value with no matching option as an empty input, so
    // the row would read as "no default set" and hide the pin the session actually uses.
    const credential = buildCredential({ id: 100, agentType: 'claude_code', defaultModel: 'claude-opus-4-1' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    const props = {
      ...baseProps(profile),
      agentModels: [
        {
          agentType: 'claude_code',
          models: [{ modelId: 'claude-opus-5', displayName: 'Claude Opus 5', description: 'Most capable' }],
        },
      ],
    };
    renderAuthedPage(<ProfilePage {...props} />, { props });

    const modelsSection = screen.getByText('Default Models').parentElement as HTMLElement;
    const select = within(modelsSection).getByRole('combobox');
    expect(select).toHaveValue('claude-opus-4-1');

    // ...and the current catalogue is still selectable from the same row.
    await userEvent.click(select);
    await userEvent.click(await screen.findByRole('option', { name: 'Claude Opus 5' }));

    expect(router.put).toHaveBeenCalledWith(
      '/profile/update_default_model',
      { agentCredentialId: 100, defaultModel: 'claude-opus-5' },
      expect.objectContaining({ preserveScroll: true, preserveState: true }),
    );
  });

  it('opens the authentication modal and starts a terminal session when Sign in again is clicked', async () => {
    const fetchSpy = authSessionFetch();
    const credential = buildCredential({ id: 400, agentType: 'claude_code', connectionStatus: 'error' });
    const profile = buildProfile({ configuredAgents: ['claude_code'], agentCredentials: [credential] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Sign in again' }));

    // Modal launches `claude` directly — the login method is chosen inside Claude's own TUI.
    expect(await screen.findByText('Authenticate Claude Code')).toBeInTheDocument();
    expect(screen.getByText('Starting authentication session...')).toBeInTheDocument();
    await waitFor(() =>
      expect(fetchSpy).toHaveBeenCalledWith('/api/v1/terminal_sessions', expect.objectContaining({ method: 'POST' })),
    );
  });

  it('starts a terminal auth session for Codex instead of linking to a hosted OAuth callback', async () => {
    const fetchSpy = authSessionFetch();
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(screen.queryByRole('link', { name: /^Connect OpenAI Codex/ })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Connect OpenAI Codex' }));

    expect(await screen.findByText('Authenticate OpenAI Codex')).toBeInTheDocument();
    await waitFor(() =>
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/terminal_sessions',
        expect.objectContaining({
          method: 'POST',
          body: JSON.stringify({
            terminalSession: { agentType: 'codex', sessionType: 'auth_setup', mode: 'interactive' },
          }),
        }),
      ),
    );
  });

  it('connects Antigravity through the same auth-session terminal as every other agent', async () => {
    const fetchSpy = authSessionFetch();
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Connect Antigravity CLI' }));

    expect(await screen.findByText('Authenticate Antigravity CLI')).toBeInTheDocument();
    await waitFor(() =>
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/terminal_sessions',
        expect.objectContaining({
          method: 'POST',
          body: JSON.stringify({
            terminalSession: { agentType: 'antigravity_cli', sessionType: 'auth_setup', mode: 'interactive' },
          }),
        }),
      ),
    );
    expect(fetchSpy).not.toHaveBeenCalledWith('/profile/update_agent_credential', expect.anything());
  });

  it('starts a stuck login over: the session is reset and a fresh one started in its place', async () => {
    installFakeWebSocket();
    let created = 0;
    const fetchSpy = profileFetch({
      'POST /api/v1/terminal_sessions': () => {
        created += 1;
        return { data: { id: created, state: 'ready', websocketUrl: `wss://term.example/${created}` } };
      },
      'GET /api/v1/terminal_sessions/:id': { data: { id: 1, state: 'ready', websocketUrl: 'wss://term.example/1' } },
      'POST /api/v1/terminal_sessions/:id/reset': { data: { id: 1, state: 'cancelled' } },
    });
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(screen.getByRole('button', { name: 'Connect OpenAI Codex' }));
    await waitFor(() => expect(FakeWebSocket.latest()?.url).toBe('wss://term.example/1'));

    await userEvent.click(screen.getByRole('button', { name: 'Start over' }));

    await waitFor(() => expect(FakeWebSocket.latest()?.url).toBe('wss://term.example/2'));
    expect(fetchSpy).toHaveBeenCalledWith(
      '/api/v1/terminal_sessions/1/reset',
      expect.objectContaining({ method: 'POST' }),
    );
  });

  // == AWS Bedrock connection ==
  //
  // Claude Code hides Bedrock errors, so a broken connection otherwise presents as an
  // agent that never answers. The profile is where the user finds out why.

  const stubAwsFetch = (state: object, health?: object, healthStatus = 200) =>
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = String(input);
      const json = (body: object, status = 200) =>
        new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

      if (url.includes('/cloud/aws_connection/health')) return json(health ?? {}, healthStatus);
      if (url.includes('/cloud/aws_connection')) return json(state);
      return json({});
    });

  // There is deliberately no separate cloud entry point: the user declares that intent by
  // picking Amazon Bedrock inside Claude Code's own login wizard, and the auth modal offers
  // the connect step when the credential helper reports there is nothing to vend.
  it('offers no separate Connect AWS button', async () => {
    stubAwsFetch({ connected: false, reason: null });
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await waitFor(() => expect(screen.getAllByRole('button', { name: /^Connect / }).length).toBeGreaterThan(0));
    expect(screen.queryByRole('button', { name: /Connect AWS/i })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Reconnect AWS/i })).not.toBeInTheDocument();
  });

  // The one question the card has to answer is "will this actually run".
  it('states plainly that a healthy connection bills to the user AWS, and where', async () => {
    stubAwsFetch({
      connected: true,
      reason: null,
      account_id: '111122223333',
      role_name: 'BedrockUser',
      region: 'us-east-1',
    });
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(await screen.findByText('Billing to your AWS')).toBeInTheDocument();
    expect(screen.getByText(/111122223333 \/ BedrockUser · us-east-1/)).toBeInTheDocument();
  });

  it('says a rotten connection needs reconnecting, with the reason', async () => {
    stubAwsFetch({ connected: false, reason: 'registration_expired' });
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    expect(await screen.findByText('AWS needs reconnecting')).toBeInTheDocument();
    expect(screen.getByText(/registration expired/i)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Test' })).toBeInTheDocument();
  });

  it('surfaces the provider message verbatim when the connection test fails', async () => {
    stubAwsFetch(
      { connected: true, reason: null },
      {
        code: 'AccessDeniedException',
        message: 'not authorized to perform bedrock:InvokeModel',
        details: { stage: 'invoke', modelId: 'm' },
      },
      502,
    );
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(await screen.findByRole('button', { name: 'Test' }));

    expect(await screen.findByText('not authorized to perform bedrock:InvokeModel')).toBeInTheDocument();
  });

  it('reports a reachable connection with the model it probed', async () => {
    stubAwsFetch({ connected: true, reason: null }, { modelId: 'us.anthropic.claude-sonnet-4-6' });
    const profile = buildProfile({ configuredAgents: [], agentCredentials: [] });
    renderAuthedPage(<ProfilePage {...baseProps(profile)} />, { props: baseProps(profile) });

    await userEvent.click(await screen.findByRole('button', { name: 'Test' }));

    expect(await screen.findByText('AWS Bedrock reachable (us.anthropic.claude-sonnet-4-6)')).toBeInTheDocument();
  });
});
