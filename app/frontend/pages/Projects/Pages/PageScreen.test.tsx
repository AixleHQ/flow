import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import dayjs from 'dayjs';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import {
  buildPage,
  buildPageMessage,
  buildPageReview,
  buildPageReviewSubmission,
  buildPageVersion,
} from 'test/factories/page';
import { buildProject } from 'test/factories/project';
import { answerFetch } from 'test/fetchStub';
import { inertiaState } from 'test/inertiaMock';
import { act, fireEvent, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import PageScreen from './PageScreen';

const project = buildProject({ id: 7, name: 'Apollo' });
const canvasOrigin = 'https://abc123def456-c.pages.test';
const canvasUrl = `${canvasOrigin}/v/2/1767225600.sig/index.html`;

const renderScreen = (props: Record<string, unknown> = {}) =>
  renderAuthedPage(<PageScreen />, {
    props: {
      project,
      projectPermissions: { canExecute: true, canManage: true },
      page: buildPage(),
      messages: [],
      versions: [buildPageVersion({ number: 1 }), buildPageVersion({ number: 2 })],
      canvasVersion: 2,
      canvasUrl,
      canvasOrigin,
      documents: [],
      reviews: [],
      reviewWork: null,
      reach: null,
      steps: [{ id: 501, name: 'Draw the page', workflowName: 'Design', workflowId: 41 }],
      expiryDays: 30,
      cableStream: 'signed-stream',
      ...props,
    },
  });

const canvasWindow = () => (screen.getByTitle(/ — (canvas|document)$/) as HTMLIFrameElement).contentWindow as Window;

const fromCanvas = (data: unknown) =>
  fireEvent(window, new MessageEvent('message', { data, origin: canvasOrigin, source: canvasWindow() }));

const comment = {
  type: 'flow:canvas',
  kind: 'comment',
  label: 'change',
  text: 'Make the price bigger',
  anchor: { selector: '#price', flow_id: 'price', quote: '$49' },
};

describe('Projects/Pages/PageScreen', () => {
  beforeEach(() => localStorage.clear());

  it('renders an agent reply as Markdown and a visitor message as plain, unverified text', () => {
    renderScreen({
      messages: [
        buildPageMessage({ id: 1, role: 'visitor', authorName: 'Ivan', body: 'Make it **bold**', via: 'canvas' }),
        buildPageMessage({
          id: 2,
          role: 'agent',
          authorName: null,
          body: 'Here is the **new layout**:\n\n- shorter table\n- one column',
          canvasVersion: 2,
          verified: true,
        }),
      ],
    });

    const visitor = screen.getByRole('article', { name: 'Message from Ivan' });
    expect(within(visitor).getByText('Make it **bold**')).toBeInTheDocument();
    expect(within(visitor).getByText('unverified')).toBeInTheDocument();
    expect(within(visitor).getByText('via canvas')).toBeInTheDocument();

    const agent = screen.getByRole('article', { name: 'Message from Page agent' });
    expect(within(agent).getByText('new layout', { selector: 'strong' })).toBeInTheDocument();
    expect(
      within(agent)
        .getAllByRole('listitem')
        .map((item) => item.textContent),
    ).toEqual(['shorter table', 'one column']);
    expect(within(agent).getByRole('button', { name: 'Show version 2' })).toBeInTheDocument();
    expect(within(agent).queryByText('unverified')).not.toBeInTheDocument();
  });

  it('frames the canvas from its own origin, sandboxed', () => {
    renderScreen();

    const frame = screen.getByTitle('Pricing page draft — canvas');
    expect(frame).toHaveAttribute('src', canvasUrl);
    expect(frame).toHaveAttribute('sandbox', 'allow-scripts allow-same-origin');
  });

  it('refuses to frame a canvas URL from any other origin', () => {
    renderScreen({ canvasUrl: 'https://elsewhere.test/v/2/x/index.html' });

    expect(screen.queryByTitle('Pricing page draft — canvas')).not.toBeInTheDocument();
  });

  it('offers to start the agent of a page with no canvas, and says it answers in the chat', async () => {
    renderScreen({
      page: buildPage({ latestVersion: 0, chatStatus: 'none', currentSessionId: null }),
      versions: [],
      canvasVersion: null,
      canvasUrl: null,
    });

    expect(screen.getByText('Nothing to show yet')).toBeInTheDocument();
    expect(screen.getByText(/Questions and answers appear here/)).toBeInTheDocument();
    expect(screen.queryByRole('combobox', { name: 'Version' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Start' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/pages/31/wake', {}, expect.anything());
  });

  it('opens a page with no canvas straight on its app', async () => {
    answerFetch({
      'POST /company/projects/7/pages/31/app': { url: 'https://abc123def456-app.pages.test/_flow/enter/1.sig' },
    });
    renderScreen({
      page: buildPage({ latestVersion: 0, app: true, appAvailable: true }),
      versions: [],
      canvasVersion: null,
      canvasUrl: null,
    });

    expect(await screen.findByTitle('Pricing page draft — app')).toHaveAttribute(
      'src',
      'https://abc123def456-app.pages.test/_flow/enter/1.sig',
    );
    expect(screen.queryByRole('radio', { name: 'Canvas' })).not.toBeInTheDocument();
    expect(screen.queryByText('Nothing to show yet')).not.toBeInTheDocument();
  });

  it('loads the app again when its agent reloads it', async () => {
    let entries = 0;
    answerFetch({
      'POST /company/projects/7/pages/31/app': () => {
        entries += 1;
        return { url: `https://abc123def456-app.pages.test/_flow/enter/${entries}.sig` };
      },
    });
    const page = buildPage({ latestVersion: 0, app: true, appAvailable: true });
    const { rerender } = renderScreen({ page, versions: [], canvasVersion: null, canvasUrl: null });
    expect(await screen.findByTitle('Pricing page draft — app')).toHaveAttribute(
      'src',
      'https://abc123def456-app.pages.test/_flow/enter/1.sig',
    );

    inertiaState.pageProps = { ...inertiaState.pageProps, page: { ...page, appGeneration: 1 } };
    rerender(<PageScreen />);

    await waitFor(() =>
      expect(screen.getByTitle('Pricing page draft — app')).toHaveAttribute(
        'src',
        'https://abc123def456-app.pages.test/_flow/enter/2.sig',
      ),
    );
  });

  it('posts a member message with the canvas version they are looking at', async () => {
    renderScreen();

    await userEvent.type(screen.getByRole('textbox', { name: 'Message' }), 'Add a FAQ');
    await userEvent.click(screen.getByRole('button', { name: 'Send' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/messages',
      { text: 'Add a FAQ', notes: [], canvas_version: 2 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('holds comments from the canvas until the member sends them with their message, in one', async () => {
    renderScreen();
    const postMessage = vi.spyOn(canvasWindow(), 'postMessage').mockImplementation(() => {});

    await userEvent.click(screen.getByRole('button', { name: 'Comment' }));
    expect(postMessage).toHaveBeenCalledWith(
      { type: 'flow:comment-mode', on: true, review: false, ask: true },
      canvasOrigin,
    );

    fromCanvas(comment);
    fromCanvas({ ...comment, label: 'remove', text: '', anchor: { flow_id: 'faq' } });
    const pending = screen.getByRole('region', { name: 'Comments not sent yet' });
    expect(within(pending).getByText('Make the price bigger')).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();

    await userEvent.type(screen.getByRole('textbox', { name: 'Message' }), 'Tighter, please');
    await userEvent.click(screen.getByRole('button', { name: 'Send (2 comments)' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/messages',
      {
        text: 'Tighter, please',
        notes: [
          {
            label: 'change',
            text: 'Make the price bigger',
            anchor: { selector: '#price', flow_id: 'price', quote: '$49' },
          },
          { label: 'remove', text: '', anchor: { flow_id: 'faq' } },
        ],
        canvas_version: 2,
      },
      expect.anything(),
    );
  });

  it('sends one comment alone and keeps the others and the message', async () => {
    renderScreen();
    fromCanvas(comment);
    fromCanvas({ ...comment, label: 'remove', text: 'Nobody reads it', anchor: { flow_id: 'faq' } });
    await userEvent.type(screen.getByRole('textbox', { name: 'Message' }), 'Tighter, please');

    await userEvent.click(screen.getByRole('button', { name: 'Send comment 2 now' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/messages',
      {
        text: '',
        notes: [{ label: 'remove', text: 'Nobody reads it', anchor: { flow_id: 'faq' } }],
        canvas_version: 2,
      },
      expect.anything(),
    );
    const options = vi.mocked(router.post).mock.calls[0][2];
    act(() => {
      void options?.onSuccess?.({ props: {} } as never);
      options?.onFinish?.({} as never);
    });

    expect(screen.queryByText('Nobody reads it')).not.toBeInTheDocument();
    expect(screen.getByText('Make the price bigger')).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Message' })).toHaveValue('Tighter, please');
  });

  it.each([
    ['none', 0, 'Your first message starts the agent.'],
    ['suspended', 0, 'Agent asleep. Your message wakes it.'],
    ['ready', 1, 'The agent is about to read your message…'],
    ['working', 2, 'The agent is working… 2 messages waiting.'],
  ] as const)('says by the composer what an agent that is %s does (%i waiting)', (chatStatus, waiting, line) => {
    renderScreen({ page: buildPage({ chatStatus, waiting }) });

    expect(screen.getByText(line)).toBeInTheDocument();
  });

  it('keeps unsent comments through a reload', () => {
    const { unmount } = renderScreen();
    fromCanvas(comment);
    unmount();

    renderScreen();

    expect(screen.getByText('Make the price bigger')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Send (1 comment)' })).toBeEnabled();
  });

  it('sends a choice from the agent’s own canvas controls at once', () => {
    renderScreen();

    fromCanvas({ type: 'flow:canvas', kind: 'choose', option: 'Plan B' });

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/messages',
      { text: 'Chose: Plan B', canvas_version: 2, via: 'canvas' },
      expect.anything(),
    );
  });

  it('gives the canvas the whole width while chat is off and nothing was said', () => {
    renderScreen({ page: buildPage({ chatEnabled: false, chatStatus: 'none' }) });

    expect(screen.queryByRole('complementary', { name: 'Discussion' })).not.toBeInTheDocument();
    expect(screen.getByRole('region', { name: 'Canvas' })).toBeInTheDocument();
  });

  it('closes the composer with a hint while chat is off', () => {
    renderScreen({
      page: buildPage({ chatEnabled: false, chatStatus: 'none' }),
      messages: [buildPageMessage({ id: 1, role: 'visitor', authorName: 'Ivan', body: 'Hello' })],
    });

    expect(screen.getByRole('textbox', { name: 'Message' })).toBeDisabled();
    expect(screen.getByText('Chat is off on this page. Turn it on in Settings.')).toBeInTheDocument();
  });

  it('gives a viewer no composer and no page actions', () => {
    renderScreen({ projectPermissions: { canExecute: false, canManage: false } });

    expect(screen.queryByRole('textbox', { name: 'Message' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Suspend' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Copy link with password' })).not.toBeInTheDocument();
  });

  it('lets a member who does not manage the project copy the link and change the settings', async () => {
    renderScreen({ projectPermissions: { canExecute: true, canManage: false } });

    expect(screen.getByRole('button', { name: 'Copy link with password' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    expect(await screen.findByRole('textbox', { name: 'Title' })).toBeEnabled();
  });

  it('suspends a running page agent and wakes a suspended one', async () => {
    const { unmount } = renderScreen({ page: buildPage({ chatStatus: 'ready' }) });
    await userEvent.click(screen.getByRole('button', { name: 'Suspend' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/pages/31/suspend', {}, expect.anything());
    unmount();

    renderScreen({ page: buildPage({ chatStatus: 'suspended' }) });
    expect(screen.queryByRole('button', { name: 'Suspend' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Wake' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/pages/31/wake', {}, expect.anything());
  });

  it('shows an earlier version through the version picker', async () => {
    renderScreen();

    await userEvent.click(screen.getByRole('combobox', { name: 'Version' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Version 1' }));

    expect(router.get).toHaveBeenCalledWith(
      '/company/projects/7/pages/31',
      { v: 1 },
      expect.objectContaining({ preserveState: true }),
    );
  });

  it('passes the link’s query and fragment on to the canvas, all but the version, and keeps them on another version', async () => {
    window.history.pushState({}, '', '/company/acme/projects/7/pages/31?from=2026-12-01&v=2&workflow=1348#week');
    try {
      renderScreen();

      expect(screen.getByTitle('Pricing page draft — canvas')).toHaveAttribute(
        'src',
        `${canvasUrl}?from=2026-12-01&workflow=1348#week`,
      );

      await userEvent.click(screen.getByRole('combobox', { name: 'Version' }));
      await userEvent.click(await screen.findByRole('option', { name: 'Version 1' }));
      expect(router.get).toHaveBeenCalledWith(
        '/company/acme/projects/7/pages/31?from=2026-12-01&workflow=1348#week',
        { v: 1 },
        expect.objectContaining({ preserveState: true }),
      );
    } finally {
      window.history.pushState({}, '', '/');
    }
  });

  it('opens the live app in its own view through an entry link fetched on demand, focused, and reloads it', async () => {
    const user = userEvent.setup();
    let entries = 0;
    answerFetch({
      'POST /company/projects/7/pages/31/app': () => {
        entries += 1;
        return { url: `https://abc123def456-app.pages.test/_flow/enter/${entries}.sig` };
      },
    });
    renderScreen({ page: buildPage({ app: true, appAvailable: true }) });
    expect(screen.queryByTitle('Pricing page draft — app')).not.toBeInTheDocument();

    await user.click(screen.getByRole('radio', { name: 'App' }));

    const frame = await screen.findByTitle('Pricing page draft — app');
    expect(frame).toHaveAttribute('src', 'https://abc123def456-app.pages.test/_flow/enter/1.sig');
    expect(frame).toHaveFocus();
    expect(screen.getByTitle('Pricing page draft — canvas')).not.toBeVisible();
    expect(screen.queryByRole('combobox', { name: 'Version' })).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Reload app' }));
    await waitFor(() =>
      expect(screen.getByTitle('Pricing page draft — app')).toHaveAttribute(
        'src',
        'https://abc123def456-app.pages.test/_flow/enter/2.sig',
      ),
    );

    await user.click(screen.getByRole('radio', { name: 'Canvas' }));
    expect(screen.getByTitle('Pricing page draft — canvas')).toHaveFocus();
    expect(screen.getByTitle('Pricing page draft — app')).not.toBeVisible();
  });

  it('says the app is asleep while its session is, and offers no App view before the agent opens one', async () => {
    const { unmount } = renderScreen();
    expect(screen.queryByRole('radio', { name: 'App' })).not.toBeInTheDocument();
    unmount();

    renderScreen({ page: buildPage({ app: true, appAvailable: false, chatStatus: 'suspended' }) });
    await userEvent.click(screen.getByRole('radio', { name: 'App' }));

    expect(screen.getByText('The session behind this app is asleep.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Reload app' })).not.toBeInTheDocument();
  });

  it('copies the link with the password, fetched on demand', async () => {
    const user = userEvent.setup();
    const fetchSpy = answerFetch({
      'POST /company/projects/7/pages/31/password': {
        password: 'p4ssw0rd-long-enough',
        link: 'https://abc123def456.pages.test/#key=p4ssw0rd-long-enough',
      },
    });
    renderScreen();

    await user.click(screen.getByRole('button', { name: 'Copy link with password' }));

    expect(await screen.findByText('Link with password copied')).toBeInTheDocument();
    expect(await navigator.clipboard.readText()).toBe('https://abc123def456.pages.test/#key=p4ssw0rd-long-enough');
    expect(fetchSpy).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/password',
      expect.objectContaining({ method: 'POST' }),
    );
  });

  it('says why a paused page is paused and turns it back on', async () => {
    renderScreen({
      page: buildPage({ state: 'paused', chatStatus: 'paused', pausedReason: 'Connect Codex to run this agent.' }),
    });

    const alert = screen.getByRole('alert', { name: 'The page is paused' });
    expect(within(alert).getByText(/Connect Codex to run this agent\./)).toBeInTheDocument();
    await userEvent.click(within(alert).getByRole('button', { name: 'Turn back on' }));

    expect(router.patch).toHaveBeenCalledWith('/company/projects/7/pages/31', { state: 'enabled' }, expect.anything());
  });

  it('turns the chat on for a page with no setup step', async () => {
    renderScreen({
      page: buildPage({ chatEnabled: false, setupStepId: null, setupStepName: null, setupWorkflowId: null }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    const chat = await screen.findByRole('switch', { name: 'Chat is off' });
    expect(chat).toBeEnabled();
    await userEvent.click(chat);

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages/31/chat',
      { enabled: true, setup_step_id: null },
      expect.anything(),
    );
  });

  it('shares the page with the company from the settings', async () => {
    renderScreen();

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    await userEvent.click(await screen.findByRole('switch', { name: 'Show to everyone in the company' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/pages/31',
      { shared_with_company: true },
      expect.anything(),
    );
  });

  it('sets the day the page expires, to the end of that day', async () => {
    renderScreen({ page: buildPage({ expiresAt: dayjs().add(2, 'day').toISOString() }) });

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    await userEvent.click(await screen.findByLabelText('Expires on'));
    await userEvent.click(await screen.findByRole('button', { name: 'In 90 days' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/pages/31',
      { expires_at: dayjs().add(90, 'day').endOf('day').toISOString() },
      expect.anything(),
    );
  });

  it('makes the page never expire, and gives a page without expiry the default one back', async () => {
    const { unmount } = renderScreen();
    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    await userEvent.click(await screen.findByRole('switch', { name: 'Never expires' }));
    expect(router.patch).toHaveBeenLastCalledWith(
      '/company/projects/7/pages/31',
      { expires_at: 'never' },
      expect.anything(),
    );
    unmount();

    renderScreen({ page: buildPage({ expiresAt: null }) });
    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    const never = await screen.findByRole('switch', { name: 'Never expires' });
    expect(never).toBeChecked();
    expect(screen.queryByLabelText('Expires on')).not.toBeInTheDocument();
    await userEvent.click(never);
    expect(router.patch).toHaveBeenLastCalledWith(
      '/company/projects/7/pages/31',
      { expires_at: dayjs().add(30, 'day').endOf('day').toISOString() },
      expect.anything(),
    );
  });

  it('says that an expired page is served again with a later day', async () => {
    renderScreen({ page: buildPage({ expiresAt: '2026-01-05T12:00:00Z', live: false }) });

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));

    expect(await screen.findByText(/Pick a later day and it is served again/)).toBeInTheDocument();
  });

  it('lists what visitors can reach in the settings', async () => {
    renderScreen({
      reach: {
        tools: ['github_pr'],
        skills: [],
        mcpServers: ['Knowledge base'],
        repositories: ['acme/site'],
        configItems: [],
        assets: [],
        pages: [],
      },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    const reach = await screen.findByRole('region', { name: 'What visitors can reach' });

    expect(
      within(reach).getByText(
        'Everyone with the password can get anything these can read, and can make the agent use anything that writes.',
      ),
    ).toBeInTheDocument();
    expect(
      within(reach).getByText((_, element) => element?.textContent === 'Connectors: Knowledge base'),
    ).toBeInTheDocument();
    expect(within(reach).queryByText('Skills:')).not.toBeInTheDocument();
  });

  it('shows the password in the settings only when asked', async () => {
    answerFetch({
      'POST /company/projects/7/pages/31/password': {
        password: 'p4ssw0rd-long-enough',
        link: 'https://abc123def456.pages.test/#key=p4ssw0rd-long-enough',
      },
    });
    renderScreen();

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    const section = await screen.findByRole('region', { name: 'Password' });
    expect(within(section).queryByDisplayValue('p4ssw0rd-long-enough')).not.toBeInTheDocument();

    await userEvent.click(within(section).getByRole('button', { name: 'Show password' }));

    expect(await within(section).findByDisplayValue('p4ssw0rd-long-enough')).toBeInTheDocument();
  });

  it('asks before it stops opening the page with a password, and says what is lost', async () => {
    renderScreen();

    await userEvent.click(screen.getByRole('button', { name: 'Settings' }));
    const section = await screen.findByRole('region', { name: 'Password' });
    await userEvent.click(within(section).getByRole('switch', { name: 'Open with a password' }));
    expect(router.patch).not.toHaveBeenCalled();

    const dialog = await screen.findByRole('dialog', { name: 'Stop opening with a password' });
    expect(within(dialog).getByText(/lose access for good/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Turn off' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/pages/31',
      { password_access: false },
      expect.anything(),
    );
  });

  it('offers no password on a page that opens in Flow only, and copies its address in Flow', async () => {
    const user = userEvent.setup();
    const writeText = vi.spyOn(navigator.clipboard, 'writeText').mockResolvedValue();
    renderScreen({ page: buildPage({ passwordAccess: false }) });

    expect(screen.queryByRole('button', { name: 'Copy link with password' })).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Copy link' }));
    expect(await screen.findByText('Link copied')).toBeInTheDocument();
    expect(writeText).toHaveBeenCalledWith(`${window.location.origin}/pages/abc123def456`);

    await user.click(screen.getByRole('button', { name: 'Settings' }));
    const section = await screen.findByRole('region', { name: 'Password' });
    expect(within(section).queryByRole('button')).not.toBeInTheDocument();
    await user.click(within(section).getByRole('switch', { name: 'Open with a password' }));
    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/7/pages/31',
      { password_access: true },
      expect.anything(),
    );
  });

  it('opens a link to Flow at once and a link to another site after the person confirms it', async () => {
    const open = vi.spyOn(window, 'open').mockReturnValue(null);
    renderScreen();

    fromCanvas({ type: 'flow:canvas', kind: 'open', url: `${window.location.origin}/legal` });
    expect(open).toHaveBeenCalledWith(`${window.location.origin}/legal`, '_blank', 'noopener,noreferrer');
    open.mockClear();

    fromCanvas({ type: 'flow:canvas', kind: 'open', url: 'https://example.com/first' });
    fromCanvas({ type: 'flow:canvas', kind: 'open', url: 'https://example.com/second' });
    const dialog = await screen.findByRole('dialog', { name: 'Open this link?' });
    expect(dialog).toHaveTextContent('https://example.com/first');
    expect(open).not.toHaveBeenCalled();

    await userEvent.click(within(dialog).getByRole('button', { name: 'Open in a new tab' }));
    expect(open).toHaveBeenCalledExactlyOnceWith('https://example.com/first', '_blank', 'noopener,noreferrer');
    open.mockRestore();
  });

  describe('with a review', () => {
    const question = { ...comment, label: 'question', text: 'Why $49?' };
    const openReview = (overrides: Parameters<typeof buildPageReview>[0] = {}, submissions: unknown[] = []) => ({
      ...buildPageReview(overrides),
      submissions,
    });
    const answerPost = (flash: Record<string, string> = {}) =>
      vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
        options?.onSuccess?.({ props: { flash } } as never);
        options?.onFinish?.({} as never);
      });
    const update = (rerender: (ui: React.ReactElement) => void, props: Record<string, unknown>) => {
      inertiaState.pageProps = { ...inertiaState.pageProps, ...props };
      rerender(<PageScreen />);
    };

    it('says what the agent asks and which task waits, and starts in comment mode with the places marked', () => {
      renderScreen({
        reviews: [
          openReview({ note: 'Check the **price**' }, [
            buildPageReviewSubmission({
              notes: [{ label: 'like', text: 'secret words', anchor: { flowId: 'hero' } }],
            }),
          ]),
        ],
      });
      const postMessage = vi.spyOn(canvasWindow(), 'postMessage').mockImplementation(() => {});
      fireEvent.load(screen.getByTitle('Pricing page draft — canvas'));

      const banner = screen.getByRole('region', { name: 'Review' });
      expect(within(banner).getByText('The agent asks for a review')).toBeInTheDocument();
      expect(within(banner).getByText('price', { selector: 'strong' })).toBeInTheDocument();
      expect(within(banner).getByRole('link', { name: 'task #12' })).toBeInTheDocument();
      expect(postMessage).toHaveBeenCalledWith(
        { type: 'flow:comment-mode', on: true, review: true, ask: true },
        canvasOrigin,
      );
      expect(postMessage).toHaveBeenCalledWith(
        { type: 'flow:marks', marks: [{ anchor: { flow_id: 'hero' }, label: 'like', text: 'Keep' }] },
        canvasOrigin,
      );
    });

    it('sends a question to the agent at once and keeps the other notes for the review', async () => {
      renderScreen({ reviews: [openReview({ onFail: 'In Progress' })] });

      fromCanvas(comment);
      expect(router.post).not.toHaveBeenCalled();
      fromCanvas(question);
      expect(router.post).toHaveBeenCalledExactlyOnceWith(
        '/company/projects/7/pages/31/messages',
        { text: '', notes: [{ label: 'question', text: 'Why $49?', anchor: comment.anchor }], canvas_version: 2 },
        expect.anything(),
      );

      await userEvent.click(screen.getByRole('button', { name: 'Finish review' }));
      const finish = screen.getByRole('region', { name: 'Your review' });
      expect(within(finish).getByText('Make the price bigger')).toBeInTheDocument();
      await userEvent.click(within(finish).getByRole('button', { name: 'Needs changes' }));
      expect(within(finish).getByText('Closes the review and moves task #12 to In Progress.')).toBeInTheDocument();
      await userEvent.type(within(finish).getByRole('textbox', { name: 'Overall note' }), 'Close, but not yet');
      answerPost();
      await userEvent.click(within(finish).getByRole('button', { name: 'Submit review' }));

      expect(router.post).toHaveBeenLastCalledWith(
        '/company/projects/7/reviews/71/submit',
        {
          verdict: 'needs_changes',
          note: 'Close, but not yet',
          notes: [{ label: 'change', text: 'Make the price bigger', anchor: comment.anchor }],
          page_version: 2,
        },
        expect.anything(),
      );
      expect(screen.queryByRole('region', { name: 'Your review' })).not.toBeInTheDocument();
      expect(localStorage).toHaveLength(0);
    });

    it('keeps a question the server refused with the notes', () => {
      renderScreen({ reviews: [openReview()] });
      answerPost({ alert: 'Chat is off on this page' });

      fromCanvas(question);

      expect(screen.getByText('Your review · 1 note')).toBeInTheDocument();
    });

    it('keeps the notes when the server refuses the review', async () => {
      renderScreen({ reviews: [openReview()] });
      fromCanvas(comment);
      await userEvent.click(screen.getByRole('button', { name: 'Finish review' }));
      answerPost({ alert: 'This review is closed' });

      await userEvent.click(screen.getByRole('button', { name: 'Submit review' }));

      expect(screen.getByRole('list', { name: 'Your notes' })).toHaveTextContent('Make the price bigger');
    });

    it('edits and removes a note before submitting, and wants a text for a question', async () => {
      renderScreen({ reviews: [openReview()] });
      fromCanvas(comment);
      fromCanvas({ type: 'flow:canvas', kind: 'choose', option: 'Plan B' });
      await userEvent.click(screen.getByRole('button', { name: 'Finish review' }));

      await userEvent.click(screen.getByRole('button', { name: 'Edit note 2' }));
      await userEvent.click(screen.getByRole('button', { name: 'Remove note 2' }));
      await userEvent.click(screen.getByRole('button', { name: 'Edit note 1' }));
      await userEvent.selectOptions(screen.getByRole('combobox', { name: 'Kind of note 1' }), 'question');
      const text = screen.getByRole('textbox', { name: 'Note 1' });
      await userEvent.clear(text);
      expect(screen.getByText('Say what to change or ask')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Submit review' })).toBeDisabled();

      await userEvent.type(text, 'Why?');
      await userEvent.click(screen.getByRole('button', { name: 'Submit review' }));
      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/reviews/71/submit',
        expect.objectContaining({
          verdict: 'none',
          notes: [{ label: 'question', text: 'Why?', anchor: comment.anchor }],
        }),
        expect.anything(),
      );
    });

    it('finishes without notes on a verdict alone', async () => {
      renderScreen({ reviews: [openReview({ mode: 'interactive', gated: false, boardTaskNumber: null })] });

      await userEvent.click(screen.getByRole('button', { name: 'Finish without notes' }));
      expect(screen.getByRole('button', { name: 'Submit review' })).toBeDisabled();
      await userEvent.click(screen.getByRole('button', { name: 'Looks good' }));

      expect(screen.getByText(/The session that asked gets your feedback/)).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Submit review' })).toBeEnabled();
    });

    it('asks before a verdict on an older version closes the review', async () => {
      renderScreen({ canvasVersion: 1, reviews: [openReview()] });

      await userEvent.click(screen.getByRole('button', { name: 'Finish without notes' }));
      await userEvent.click(screen.getByRole('button', { name: 'Looks good' }));
      await userEvent.click(screen.getByRole('button', { name: 'Submit review' }));
      const dialog = await screen.findByRole('dialog', { name: 'Version 2 is out' });
      expect(dialog).toHaveTextContent('Your verdict is about version 1');
      expect(router.post).not.toHaveBeenCalled();

      await userEvent.click(within(dialog).getByRole('button', { name: 'Show version 2' }));
      expect(router.get).toHaveBeenCalledWith('/company/projects/7/pages/31', {}, expect.anything());
      expect(router.post).not.toHaveBeenCalled();

      await userEvent.click(screen.getByRole('button', { name: 'Submit review' }));
      answerPost();
      await userEvent.click(await screen.findByRole('button', { name: 'Submit for version 1' }));
      expect(router.post).toHaveBeenCalledExactlyOnceWith(
        '/company/projects/7/reviews/71/submit',
        { verdict: 'looks_good', note: '', notes: [], page_version: 1, confirm_older_version: true },
        expect.anything(),
      );
      expect(screen.queryByRole('region', { name: 'Your review' })).not.toBeInTheDocument();
    });

    it('sends notes alone on an older version without asking', async () => {
      renderScreen({ canvasVersion: 1, reviews: [openReview()] });
      fromCanvas(comment);

      await userEvent.click(screen.getByRole('button', { name: 'Finish review' }));
      await userEvent.click(screen.getByRole('button', { name: 'Submit review' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/reviews/71/submit',
        expect.objectContaining({ verdict: 'none', page_version: 1 }),
        expect.anything(),
      );
    });

    it('asks before it turns the chat on for a question, then asks the agent', async () => {
      renderScreen({ page: buildPage({ chatEnabled: false, chatStatus: 'none' }), reviews: [openReview()] });

      fromCanvas(question);
      expect(router.post).not.toHaveBeenCalled();
      const dialog = await screen.findByRole('dialog', { name: 'Chat is off on this page' });
      answerPost();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Turn chat on and ask' }));

      expect(vi.mocked(router.post).mock.calls.map(([url, data]) => [url, data])).toEqual([
        ['/company/projects/7/pages/31/chat', { enabled: true }],
        [
          '/company/projects/7/pages/31/messages',
          { text: '', notes: [{ label: 'question', text: 'Why $49?', anchor: comment.anchor }], canvas_version: 2 },
        ],
      ]);
    });

    it('keeps the question as a note when the member leaves the chat off', async () => {
      renderScreen({ page: buildPage({ chatEnabled: false, chatStatus: 'none' }), reviews: [openReview()] });

      fromCanvas(question);
      const dialog = await screen.findByRole('dialog', { name: 'Chat is off on this page' });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Add to review' }));

      expect(router.post).not.toHaveBeenCalled();
      expect(screen.getByText('Your review · 1 note')).toBeInTheDocument();
    });

    it('shows the answer under its question, to reply to or to make a change of', async () => {
      renderScreen({
        reviews: [openReview()],
        messages: [
          buildPageMessage({
            id: 1,
            n: 4,
            authorName: 'Pat',
            text: '',
            canvasVersion: 2,
            notes: [{ label: 'question', text: 'Why $49?', anchor: { flowId: 'price', quote: '$49' } }],
          }),
          buildPageMessage({ id: 2, n: 5, role: 'agent', body: 'It covers the costs.', replyToN: 4 }),
        ],
      });

      const thread = screen.getByRole('article', { name: 'Message from Pat' });
      expect(within(thread).getByText('It covers the costs.')).toBeInTheDocument();

      await userEvent.click(within(thread).getByRole('button', { name: 'Make it a change' }));
      await userEvent.type(within(thread).getByRole('textbox', { name: 'What should change?' }), 'Say so');
      await userEvent.click(within(thread).getByRole('button', { name: 'Add to review' }));
      expect(screen.getByText('Your review · 1 note')).toBeInTheDocument();

      await userEvent.click(within(thread).getByRole('button', { name: 'Reply' }));
      expect(screen.getByText('Replying about “$49”')).toBeInTheDocument();
      await userEvent.type(screen.getByRole('textbox', { name: 'Message' }), 'Which costs?');
      await userEvent.click(screen.getByRole('button', { name: 'Send' }));
      expect(router.post).toHaveBeenLastCalledWith(
        '/company/projects/7/pages/31/messages',
        { text: 'Which costs?', notes: [], canvas_version: 2, reply_to: 4 },
        expect.anything(),
      );
    });

    it("accepts a visitor's verdict on a review of an automatic step, and says what it does", async () => {
      renderScreen({
        reviews: [
          openReview({ onFail: 'In Progress' }, [
            buildPageReviewSubmission({ id: 90, reviewerName: 'Pat', verified: false, verdict: 'needs_changes' }),
            buildPageReviewSubmission({ id: 91, reviewerName: 'Lee', verified: false, verdict: 'none' }),
            buildPageReviewSubmission({ id: 92, reviewerName: 'Olga', verified: true, verdict: 'looks_good' }),
          ]),
        ],
      });

      expect(screen.getAllByRole('button', { name: 'Accept this verdict' })).toHaveLength(1);
      const pat = screen.getByRole('article', { name: 'Review from Pat' });
      expect(within(pat).getByText('Pat (visitor)')).toBeInTheDocument();
      expect(within(pat).getByText(/Name not verified · version 2/)).toBeInTheDocument();
      expect(within(pat).getByText('Closes the review and moves task #12 to In Progress.')).toBeInTheDocument();
      await userEvent.click(within(pat).getByRole('button', { name: 'Accept this verdict' }));
      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/reviews/71/accept',
        { submission_id: 90 },
        expect.anything(),
      );
    });

    it("asks before it accepts a visitor's verdict on an older version", async () => {
      renderScreen({
        reviews: [
          openReview({}, [
            buildPageReviewSubmission({
              id: 90,
              reviewerName: 'Pat',
              verified: false,
              verdict: 'looks_good',
              pageVersion: 1,
            }),
          ]),
        ],
      });

      await userEvent.click(screen.getByRole('button', { name: 'Accept this verdict' }));
      const dialog = await screen.findByRole('dialog', { name: 'Version 2 is out' });
      expect(dialog).toHaveTextContent('The verdict of Pat is about version 1.');
      expect(router.post).not.toHaveBeenCalled();

      await userEvent.click(within(dialog).getByRole('button', { name: 'Accept for version 1' }));
      expect(router.post).toHaveBeenCalledExactlyOnceWith(
        '/company/projects/7/reviews/71/accept',
        { submission_id: 90, confirm_older_version: true },
        expect.anything(),
      );
    });

    it('says who closed the review, that the agent works on it, and opens it again', async () => {
      renderScreen({
        reviews: [
          openReview({
            state: 'completed',
            verdict: 'changes_requested',
            closedByName: 'Olga',
            closedAt: '2026-12-01T12:00:00Z',
          }),
        ],
        reviewWork: { runId: 611, sessionId: null, taskColumn: 'In Progress' },
      });

      const banner = screen.getByRole('region', { name: 'Review' });
      expect(within(banner).getByText('The agent is working on version 3')).toBeInTheDocument();
      expect(within(banner).getByText('Olga closed the review · task #12: In Progress')).toBeInTheDocument();
      expect(within(banner).getByRole('link', { name: 'Watch the run' })).toHaveAttribute(
        'href',
        '/company/projects/7/workflow_runs/611',
      );
      await userEvent.click(within(banner).getByRole('button', { name: 'Open the review again' }));
      expect(router.post).toHaveBeenCalledWith('/company/projects/7/reviews/71/reopen');
    });

    it('holds a new version while the member has notes on the one they read', async () => {
      const { rerender } = renderScreen({ reviews: [openReview()] });
      fromCanvas(comment);
      const newer = `${canvasOrigin}/v/3/1767225700.sig/index.html`;

      update(rerender, { page: buildPage({ latestVersion: 3 }), canvasVersion: 3, canvasUrl: newer });
      expect(screen.getByTitle('Pricing page draft — canvas')).toHaveAttribute('src', canvasUrl);

      await userEvent.click(screen.getByRole('button', { name: 'Show version 3' }));
      expect(screen.getByTitle('Pricing page draft — canvas')).toHaveAttribute('src', newer);
      expect(screen.getByText('Your review · 1 note')).toBeInTheDocument();
    });

    it('keeps the notes as comments for the agent when the review closes meanwhile', () => {
      const { rerender } = renderScreen({ reviews: [openReview()] });
      fromCanvas(comment);

      update(rerender, { reviews: [openReview({ state: 'completed', closedAt: '2026-12-01T12:00:00Z' })] });

      expect(screen.getByRole('button', { name: 'Send (1 comment)' })).toBeEnabled();

      update(rerender, { page: buildPage({ chatEnabled: false, chatStatus: 'none' }) });
      expect(screen.getByText(/To send them, turn chat on in Settings/)).toBeInTheDocument();
    });

    it('opens a document to show the place of a note on it', async () => {
      const reportUrl = `${canvasOrigin}/v/2/1767225600.sig/documents/report.docx?view=document`;
      renderScreen({
        documents: [{ path: 'documents/report.docx', name: 'report.docx', kind: 'docx', url: reportUrl }],
        reviews: [
          openReview({}, [
            buildPageReviewSubmission({
              notes: [
                {
                  label: 'question',
                  text: 'Which week?',
                  anchor: { flowId: 'page-2', quote: '12', file: 'documents/report.docx' },
                },
              ],
            }),
          ]),
        ],
      });

      await userEvent.click(screen.getByRole('button', { name: 'Show report.docx: “12” on the page' }));
      const frame = screen.getByTitle('report.docx — document') as HTMLIFrameElement;
      expect(frame).toHaveAttribute('src', reportUrl);
      const postMessage = vi.spyOn(frame.contentWindow as Window, 'postMessage').mockImplementation(() => {});
      fireEvent.load(frame);
      expect(postMessage).toHaveBeenCalledWith(
        { type: 'flow:highlight', anchor: { flow_id: 'page-2', quote: '12', file: 'documents/report.docx' } },
        canvasOrigin,
      );

      fromCanvas(comment);
      await userEvent.click(screen.getByRole('combobox', { name: 'Show' }));
      expect(screen.getByRole('option', { name: 'report.docx · 1 note' })).toBeInTheDocument();
    });

    it('finds a document by name in a long list', async () => {
      const document = (name: string, kind: string) => ({
        path: `documents/${name}`,
        name,
        kind,
        url: `${canvasOrigin}/v/2/1767225600.sig/documents/${name}?view=document`,
      });
      const report = document('report.pdf', 'pdf');
      const extras = Array.from({ length: 24 }, (_, i) =>
        document(`extra-${String(i + 1).padStart(2, '0')}.csv`, 'sheet'),
      );
      renderScreen({ documents: [...extras, report] });

      const show = screen.getByRole('combobox', { name: 'Show' });
      await userEvent.click(show);
      await userEvent.keyboard('report');
      expect(screen.getByRole('option', { name: 'report.pdf' })).toBeInTheDocument();
      expect(screen.queryByRole('option', { name: 'extra-01.csv' })).not.toBeInTheDocument();

      await userEvent.click(screen.getByRole('option', { name: 'report.pdf' }));
      expect(screen.getByTitle('report.pdf — document')).toHaveAttribute('src', report.url);
    });

    it('shows how far each feedback got to the session that asked', () => {
      renderScreen({
        reviews: [
          openReview({ mode: 'interactive', gated: false }, [
            buildPageReviewSubmission({
              id: 1,
              reviewerName: 'Olga',
              delivery: 'delivered',
              deliveredAt: '2026-12-09T17:51:00Z',
            }),
            buildPageReviewSubmission({ id: 2, reviewerName: 'Pat', delivery: 'waiting' }),
            buildPageReviewSubmission({ id: 3, reviewerName: 'Sam', delivery: 'undeliverable' }),
          ]),
        ],
      });

      const from = (name: string) => within(screen.getByRole('article', { name: `Review from ${name}` }));
      expect(from('Olga').getByText(/^Reached the session/)).toBeInTheDocument();
      expect(from('Pat').getByText('Waiting to reach the session')).toBeInTheDocument();
      expect(from('Sam').getByText('Not delivered: the session that asked has ended')).toBeInTheDocument();
    });

    it('says a review was closed because the session that asked ended', () => {
      renderScreen({
        reviews: [
          openReview({
            mode: 'interactive',
            gated: false,
            state: 'completed',
            closedReason: 'session_ended',
            closedAt: '2026-12-01T12:00:00Z',
          }),
        ],
      });

      expect(screen.getByText(/^Closed when the session that asked ended/)).toBeInTheDocument();
    });

    it('lets a viewer read the discussion and nothing more', () => {
      renderScreen({
        projectPermissions: { canExecute: false, canManage: false },
        reviews: [
          openReview({}, [buildPageReviewSubmission({ reviewerName: 'Pat', verified: false, verdict: 'looks_good' })]),
        ],
      });
      fromCanvas(comment);

      expect(screen.getByRole('article', { name: 'Review from Pat' })).toBeInTheDocument();
      for (const name of ['Accept this verdict', 'Finish without notes', 'Finish review', 'Comment']) {
        expect(screen.queryByRole('button', { name })).not.toBeInTheDocument();
      }
    });
  });
});
