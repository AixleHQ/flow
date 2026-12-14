import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import { postNavigate } from 'shared/lib/postNavigate';

import McpAuthorize from './McpAuthorize';

vi.mock('shared/lib/postNavigate', () => ({ postNavigate: vi.fn() }));

const authorizeParams = {
  responseType: 'code',
  clientId: 'https://claude.ai/oauth/claude-code-client-metadata',
  redirectUri: 'http://localhost:3118/callback',
  codeChallenge: 'x'.repeat(43),
  codeChallengeMethod: 'S256',
  state: 'abc',
};

const globex = { name: 'Globex', stepUpUrl: '/mcp-oauth/authorize/step_up?company_id=7' };

const ready = {
  state: 'ready' as const,
  client: { name: 'Claude Code', host: 'claude.ai', label: 'Claude Code (claude.ai)', verified: true },
  destination: 'an app on this computer (localhost)',
  onThisComputer: true,
  account: { name: 'Ada Lovelace', email: 'ada@acme.test' },
  companies: ['Acme'],
  excludedCompanies: [],
  authorizeUrl: '/mcp-oauth/authorize',
  authorizeParams,
};

describe('McpAuthorize', () => {
  it('names the app, the account and the companies it will reach, and allows it', async () => {
    renderPage(<McpAuthorize {...ready} />);

    expect(screen.getByRole('heading', { name: 'Connect Claude Code (claude.ai) to Aixle' })).toBeInTheDocument();
    expect(screen.getByText(/will use Aixle as/)).toHaveTextContent('Ada Lovelace (ada@acme.test)');
    expect(screen.getByText('Acme')).toBeInTheDocument();
    expect(
      screen.getByText(/Only allow this if you started connecting from an app on this computer/),
    ).toBeInTheDocument();
    expect(screen.queryByText(/cannot verify this app/)).not.toBeInTheDocument();
    expect(screen.queryByText('Claude Code (claude.ai)', { selector: 'strong' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Allow' }));
    expect(postNavigate).toHaveBeenCalledWith('/mcp-oauth/authorize', { ...authorizeParams, decision: 'allow' });
  });

  it('denies', async () => {
    renderPage(<McpAuthorize {...ready} />);

    await userEvent.click(screen.getByRole('button', { name: 'Deny' }));
    expect(postNavigate).toHaveBeenLastCalledWith('/mcp-oauth/authorize', { ...authorizeParams, decision: 'deny' });
  });

  it('warns that a self-registered app names itself', () => {
    renderPage(
      <McpAuthorize
        {...ready}
        client={{ name: 'Claude', host: null, label: 'Claude', verified: false }}
        destination="evil.example"
        onThisComputer={false}
      />,
    );

    expect(screen.getByText(/Aixle cannot verify this app/)).toBeInTheDocument();
    expect(screen.getByText(/goes back to/)).toHaveTextContent('evil.example');
  });

  it('says which companies the sign-in leaves out, and links to the sign-in each requires', () => {
    renderPage(<McpAuthorize {...ready} excludedCompanies={[globex]} />);

    expect(screen.getByText(/Not Globex: it requires a different sign-in method/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Sign in to Globex the way it requires' })).toHaveAttribute(
      'href',
      globex.stepUpUrl,
    );
  });

  it('asks for the sign-in a company requires when none is reached', () => {
    renderPage(<McpAuthorize state="no_company" excludedCompanies={[globex]} />);

    expect(screen.getByRole('heading', { name: 'Sign in the way your company requires' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Sign in to Globex the way it requires' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Allow' })).not.toBeInTheDocument();
  });

  it('asks to sign an Aixle app in, and says where to sign it out', () => {
    renderPage(
      <McpAuthorize
        {...ready}
        client={{ name: 'Aixle Work', host: 'flow.aixle.test', label: 'Aixle Work', verified: true, firstParty: true }}
        scopes={['mcp', 'cli']}
      />,
    );

    expect(screen.getByRole('heading', { name: 'Sign in to Aixle Work' })).toBeInTheDocument();
    expect(screen.getByText('Aixle Work', { selector: 'strong' })).toBeInTheDocument();
    expect(screen.getByText(/will use Aixle as/)).toHaveTextContent(
      'see your companies and projects, and read and manage your Inbox; list your projects',
    );
    expect(screen.getByText(/sign it out at any time in your profile, under Security/)).toBeInTheDocument();
  });

  it('shows why an app cannot connect', () => {
    renderPage(<McpAuthorize state="invalid" message="This app is not registered with Aixle" />);

    expect(screen.getByRole('heading', { name: 'This app cannot connect' })).toBeInTheDocument();
    expect(screen.getByText('This app is not registered with Aixle')).toBeInTheDocument();
  });
});
