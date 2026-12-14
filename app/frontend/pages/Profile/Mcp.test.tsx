import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import ProfileMcpPage from './Mcp';

const boardTools = [
  { name: 'list_board_tasks', description: 'Tasks on a board.', readOnly: true },
  { name: 'move_board_task', description: 'Move a card.', readOnly: false },
];

const accountTools = [{ name: 'list_projects', description: 'Projects you can access.', readOnly: true }];

const toolGroups = [
  { tag: 'account', title: 'Account & projects', blurb: 'Where every flow starts.', tools: accountTools },
  { tag: 'board', title: 'Board', blurb: null, tools: boardTools },
];

const buildMcp = (overrides = {}) => ({
  enabled: false,
  lastUsedAt: null,
  serverUrl: 'https://flow.example.com/mcp',
  serverName: 'flow',
  token: null,
  toolGroups,
  enabledTools: null,
  apps: [],
  ...overrides,
});

const renderPageWith = (mcp = buildMcp()) => renderAuthedPage(<ProfileMcpPage mcp={mcp} />, { props: { mcp } });

// The picker starts collapsed — the full registry is ~85 rows — so a tool's
// checkbox only exists once its group is open.
const openGroup = (title: string) => userEvent.click(screen.getByRole('button', { name: new RegExp(title) }));

afterEach(() => {
  vi.restoreAllMocks();
});

describe('Profile MCP tab', () => {
  it('creates a token by posting to the regenerate-token route when there is none', async () => {
    renderPageWith();

    expect(screen.queryByRole('button', { name: 'Disable all MCP access' })).not.toBeInTheDocument();
    expect(screen.queryByText(/MCP access is enabled/)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Create token' }));

    expect(router.post).toHaveBeenCalledWith(
      '/profile/regenerate_mcp_token',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('regenerates and disables the token via the router when MCP is enabled', async () => {
    renderPageWith(buildMcp({ enabled: true, lastUsedAt: '2026-03-01T12:00:00Z' }));

    expect(screen.getByText(/MCP access is enabled/)).toHaveTextContent(/Last used/);

    await userEvent.click(screen.getByRole('button', { name: 'Regenerate token' }));
    expect(router.post).toHaveBeenCalledWith(
      '/profile/regenerate_mcp_token',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Disable all MCP access' }));
    expect(router.delete).toHaveBeenCalledWith(
      '/profile/disable_mcp_token',
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('shows the not-used-yet hint when MCP is enabled but has never been used', () => {
    renderPageWith(buildMcp({ enabled: true }));

    expect(screen.getByText(/MCP access is enabled/)).toHaveTextContent(/Not used yet/);
  });

  it('renders the one-time token with a Claude command carrying the server name and URL', () => {
    renderPageWith(buildMcp({ enabled: true, token: 'amcp_tok_abc123' }));

    expect(screen.getByText('Your token — copy it now, it will not be shown again:')).toBeInTheDocument();
    expect(screen.getByText('amcp_tok_abc123')).toBeInTheDocument();

    const command = screen.getByTestId('mcp-claude-command');
    expect(command).toHaveTextContent('claude mcp add flow --transport http https://flow.example.com/mcp');
    expect(command).toHaveTextContent('Authorization: Bearer amcp_tok_abc123');
  });

  it('renders a Codex command that reads the token from an exported env var', () => {
    renderPageWith(buildMcp({ enabled: true, token: 'amcp_tok_abc123' }));

    const command = screen.getByText(/codex mcp add flow/);
    expect(command).toHaveTextContent('export FLOW_MCP_TOKEN="amcp_tok_abc123"');
    expect(command).toHaveTextContent(
      'codex mcp add flow --url https://flow.example.com/mcp --bearer-token-env-var FLOW_MCP_TOKEN',
    );
  });

  it('keeps showing the one-time token while taking it out of the history entry Back returns to', () => {
    renderPageWith(buildMcp({ enabled: true, token: 'amcp_tok_abc123' }));

    expect(router.replaceProp).toHaveBeenCalledWith('mcp.token', null);
    expect(screen.getByTestId('mcp-token')).toHaveTextContent('amcp_tok_abc123');
  });

  // Create token is a router.post, which Inertia answers without remounting the page.
  it('shows a token that arrives while the page is already open', () => {
    const { rerender } = renderPageWith();

    rerender(<ProfileMcpPage mcp={buildMcp({ enabled: true, token: 'amcp_tok_new' })} />);

    expect(screen.getByTestId('mcp-token')).toHaveTextContent('amcp_tok_new');
  });

  it('takes the token off the screen once MCP is disabled', () => {
    const { rerender } = renderPageWith(buildMcp({ enabled: true, token: 'amcp_tok_abc123' }));

    rerender(<ProfileMcpPage mcp={buildMcp({ enabled: false })} />);

    expect(screen.queryByTestId('mcp-token')).not.toBeInTheDocument();
  });

  // Cursor installs from a deeplink whose `config` is the base64 of the server
  // entry alone — decoded here so a wrong shape fails loudly rather than
  // silently producing a link Cursor rejects.
  it('offers a Cursor install deeplink carrying the URL and bearer token', () => {
    renderPageWith(buildMcp({ enabled: true, token: 'amcp_tok_abc123' }));

    const link = screen.getByRole('link', { name: 'Add to Cursor' });
    const href = link.getAttribute('href') ?? '';
    expect(href).toContain('cursor://anysphere.cursor-deeplink/mcp/install?name=flow');

    const config = new URL(href).searchParams.get('config') ?? '';
    expect(JSON.parse(atob(config))).toEqual({
      url: 'https://flow.example.com/mcp',
      headers: { Authorization: 'Bearer amcp_tok_abc123' },
    });
  });

  it('hides the token snippets until a token has been generated', () => {
    renderPageWith(buildMcp({ enabled: true }));

    expect(screen.queryByRole('link', { name: 'Add to Cursor' })).not.toBeInTheDocument();
    expect(screen.queryByTestId('mcp-claude-command')).not.toBeInTheDocument();
    expect(screen.queryByText(/codex mcp add/)).not.toBeInTheDocument();
  });

  it('gives apps that sign in the server URL alone, with no token', () => {
    renderPageWith();

    expect(screen.getByTestId('mcp-server-url')).toHaveTextContent('https://flow.example.com/mcp');
    expect(screen.getByTestId('mcp-claude-oauth-command')).toHaveTextContent(
      'claude mcp add flow --transport http https://flow.example.com/mcp',
    );
    expect(screen.getByTestId('mcp-claude-oauth-command')).not.toHaveTextContent('Authorization');
  });

  it('lists connected apps and disconnects one', async () => {
    renderPageWith(
      buildMcp({
        apps: [{ id: 7, name: 'Claude (claude.ai)', createdAt: '2026-11-18T10:00:00Z', lastUsedAt: null }],
      }),
    );

    expect(screen.getByText('Claude (claude.ai)')).toBeInTheDocument();
    expect(screen.getByText(/not used yet/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Disconnect Claude (claude.ai)' }));
    expect(router.delete).toHaveBeenCalledWith(
      '/profile/mcp_apps/7',
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('offers to disable all access when only apps are connected', async () => {
    renderPageWith(
      buildMcp({
        apps: [{ id: 7, name: 'Claude Code (claude.ai)', createdAt: '2026-11-18T10:00:00Z', lastUsedAt: null }],
      }),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Disable all MCP access' }));
    expect(router.delete).toHaveBeenCalledWith(
      '/profile/disable_mcp_token',
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('says which Aixle apps use the server and that disabling it keeps them signed in', () => {
    renderPageWith(buildMcp({ signedInApps: ['Aixle Work'] }));

    expect(screen.getByText(/Aixle Work uses this server too/)).toHaveTextContent(
      'Disabling MCP access takes it away from it and keeps it signed in',
    );
    expect(screen.getByRole('button', { name: 'Disable all MCP access' })).toBeInTheDocument();
  });

  it('treats a null selection as every tool enabled', () => {
    renderPageWith();

    expect(screen.getByText('3 / 3')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save tools' })).toBeDisabled();
  });

  it('saves a narrowed selection, sending only the checked tool names', async () => {
    renderPageWith();

    await openGroup('Board');
    // A tool that changes something is marked in its description, so the row
    // says what enabling it lets the agent do.
    expect(screen.getByText(/Move a card\. · writes/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('checkbox', { name: 'move_board_task' }));

    expect(screen.getByText('2 / 3')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Save tools' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/profile/update_mcp_tools',
      { toolNames: ['list_projects', 'list_board_tasks'] },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('renders a stored selection with only those tools checked', async () => {
    renderPageWith(buildMcp({ enabledTools: ['list_projects'] }));

    expect(screen.getByText('1 / 3')).toBeInTheDocument();

    await openGroup('Board');
    expect(screen.getByRole('checkbox', { name: 'list_board_tasks' })).not.toBeChecked();
  });

  it('clears and re-selects every tool from the header actions', async () => {
    renderPageWith();

    await userEvent.click(screen.getByRole('button', { name: 'Clear' }));
    expect(screen.getByText('0 / 3')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Select all' }));
    expect(screen.getByText('3 / 3')).toBeInTheDocument();
    // Back to the stored state, so there is nothing to save.
    expect(screen.getByRole('button', { name: 'Save tools' })).toBeDisabled();
  });
});
