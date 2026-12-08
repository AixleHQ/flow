import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import type { AgentCredential } from '@/types/generated';
import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { buildAgentCredential } from 'test/factories/agentCredential';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import AgentsShow from './Show';

const render = (credentials: AgentCredential[], connectClientName: string | null = 'Acme') =>
  renderPage(<AgentsShow />, {
    props: {
      ...buildAgencyPageProps(),
      credentials,
      runtimeOrder: credentials.map((credential) => credential.agentType),
      connectClientName,
    },
  });

const claude = buildAgentCredential({ id: 1, agentType: 'claude_code', lastUsedAt: '2026-12-01T10:00:00Z' });
const codex = buildAgentCredential({ id: 2, agentType: 'codex' });

describe('Agency/Agents/Show', () => {
  it('lists the agency credentials in run order with their status', () => {
    render([
      claude,
      codex,
      buildAgentCredential({ id: 3, agentType: 'cursor_cli', connectionStatus: 'error', launchable: false }),
    ]);

    const [first, second, third] = within(screen.getByRole('list', { name: 'Run order' })).getAllByRole('listitem');
    expect(within(first).getByText('Claude Code')).toBeInTheDocument();
    expect(within(first).getByText('Connected')).toBeInTheDocument();
    expect(within(first).getByText(/Last used/)).toBeInTheDocument();
    expect(within(second).getByText('OpenAI Codex')).toBeInTheDocument();
    expect(within(second).getByText(/Not used yet/)).toBeInTheDocument();
    expect(within(third).getByText('Cursor CLI')).toBeInTheDocument();
    expect(within(third).getByText('Sign-in required')).toBeInTheDocument();
    expect(within(third).getByText('Passed over: sign in again to use it')).toBeInTheDocument();
    const signIn = within(third).getByRole('link', { name: 'Sign in again' });
    expect(signIn).toHaveAttribute('href', '/agency/northwind/agents/connect');
  });

  it('saves a new run order when an agent moves', async () => {
    render([claude, codex]);

    expect(screen.getByRole('button', { name: 'Move Claude Code up' })).toBeDisabled();
    await userEvent.click(screen.getByRole('button', { name: 'Move OpenAI Codex up' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/agency/northwind/agents',
      { runtime_order: ['codex', 'claude_code'] },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('connects through the profile in the first client, and says the login is kept for the agency', () => {
    render([], 'Acme');

    const connect = screen.getByRole('link', { name: 'Connect an agent' });
    expect(connect).toHaveAttribute('href', '/agency/northwind/agents/connect');
    expect(screen.getByText(/opens your profile in Acme/)).toHaveTextContent('stored for Northwind Partners');
    expect(screen.getByText('No agents connected yet')).toBeInTheDocument();
  });

  it('cannot connect anything without a client to connect from', () => {
    render([], null);

    expect(screen.getByRole('button', { name: 'Connect an agent' })).toBeDisabled();
    expect(screen.getByText('You need at least one client to connect an agent from.')).toBeInTheDocument();
  });

  it('disconnects a credential once confirmed', async () => {
    render([claude]);

    await userEvent.click(screen.getByRole('button', { name: 'Disconnect Claude Code' }));
    const dialog = await screen.findByRole('dialog', { name: 'Disconnect Claude Code' });
    expect(router.delete).not.toHaveBeenCalled();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Disconnect' }));

    expect(router.delete).toHaveBeenCalledWith('/agency/northwind/agents/1', { preserveScroll: true });
  });
});
