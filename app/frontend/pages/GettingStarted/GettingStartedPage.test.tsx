import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it } from 'vitest';

import type { CurrentUser } from '@/types/generated';
import { buildSharedPermissions, buildSharedUser } from 'test/factories/sharedProps';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { ProductTourProvider } from 'shared/lib/productTour';
import {
  companyGettingStartedBuildWithAiPath,
  companyProductTourPath,
  companyProjectsPath,
  mcpProfilePath,
  profilePath,
  templatesPath,
} from 'shared/routes';

import GettingStartedPage from './GettingStartedPage';

const fakeHighlighter = { show: () => {}, clear: () => {} };

const renderGettingStarted = ({
  agents = ['claude_code'] as CurrentUser['configuredAgents'],
  canWrite = true,
  helloFlowAvailable = true,
  productTour = null as CurrentUser['productTour'],
} = {}) =>
  renderAuthedPage(
    <ProductTourProvider initialPage={null} highlighter={fakeHighlighter}>
      <GettingStartedPage />
    </ProductTourProvider>,
    {
      props: {
        currentUser: buildSharedUser({ configuredAgents: agents, productTour }),
        permissions: buildSharedPermissions({ canWrite }),
        helloFlowAvailable,
        helloFlowPath: '/templates/aixle/hello-flow',
        hasProjects: false,
      },
    },
  );

describe('GettingStarted/GettingStartedPage', () => {
  beforeEach(() => localStorage.clear());

  it('welcomes a member with a connected agent and starts tour A from the projects page', async () => {
    renderGettingStarted();

    expect(screen.getByRole('heading', { level: 1, name: /^Welcome to Flow/ })).toBeInTheDocument();
    const connect = screen.getByRole('region', { name: 'Connect an agent' });
    expect(within(connect).getByText('Connected')).toBeInTheDocument();
    expect(within(connect).getByRole('link', { name: 'Manage agents' })).toHaveAttribute('href', profilePath());
    expect(screen.getByRole('link', { name: 'Browse templates' })).toHaveAttribute('href', templatesPath());
    expect(screen.getByRole('link', { name: 'Set up Personal MCP' })).toHaveAttribute('href', mcpProfilePath());

    await userEvent.click(screen.getByRole('button', { name: 'Start tour' }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
  });

  it('holds back the tour, templates and AI Builder until an agent is connected, but not Personal MCP', () => {
    renderGettingStarted({ agents: [] });

    expect(screen.getByRole('link', { name: 'Connect agent' })).toHaveAttribute('href', profilePath());
    expect(screen.queryByText('Connected')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Start tour' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Browse templates' })).toBeDisabled();
    expect(
      within(screen.getByRole('region', { name: 'Build your own' })).getByRole('button', { name: 'Build with AI' }),
    ).toBeDisabled();
    for (const card of ['Take the product tour', 'Browse templates']) {
      expect(
        within(screen.getByRole('region', { name: card })).getByText('Connect an agent first'),
      ).toBeInTheDocument();
    }
    expect(screen.getByText('Build with AI needs a connected agent')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Set up Personal MCP' })).toHaveAttribute('href', mcpProfilePath());
  });

  it('leaves the tour out where the starter template is not in the catalog', () => {
    renderGettingStarted({ helloFlowAvailable: false });

    expect(screen.queryByRole('region', { name: 'Take the product tour' })).not.toBeInTheDocument();
    expect(screen.getByRole('region', { name: 'Browse templates' })).toBeInTheDocument();
    expect(screen.getByRole('region', { name: 'Build your own' })).toBeInTheDocument();
  });

  it('builds with AI through the server, which picks or creates the project', async () => {
    renderGettingStarted();

    const buildYourOwn = screen.getByRole('region', { name: 'Build your own' });
    await userEvent.click(within(buildYourOwn).getByRole('button', { name: 'Build with AI' }));

    expect(router.post).toHaveBeenCalledWith(companyGettingStartedBuildWithAiPath());
  });

  it('gives a viewer only the tour, with what it covers, open without an agent or the starter template', async () => {
    renderGettingStarted({ agents: [], canWrite: false, helloFlowAvailable: false });

    expect(screen.queryByRole('region', { name: 'Connect an agent' })).not.toBeInTheDocument();
    expect(screen.queryByRole('region', { name: 'Build your own' })).not.toBeInTheDocument();
    expect(screen.getByText('How a workflow runs, step by step')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Start tour' }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
  });

  it('offers to continue a paused tour or start it over', async () => {
    localStorage.setItem(
      'product-tour',
      JSON.stringify({
        tour: {
          variant: 'a',
          stepId: 'a-install',
          projectId: null,
          runId: null,
          pausedAt: '/templates/aixle/hello-flow',
        },
        watched: null,
      }),
    );
    renderGettingStarted();

    expect(screen.getByText('Step 4 of 13')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Start over' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Continue tour' }));

    expect(router.visit).toHaveBeenCalledWith('/templates/aixle/hello-flow', expect.anything());
  });

  it('marks a finished tour as completed and offers to replay it', async () => {
    renderGettingStarted({
      productTour: { variant: 'a', aFinished: true, bFinished: false, helloFlowAvailable: true },
    });

    const tour = screen.getByRole('region', { name: 'Take the product tour' });
    expect(within(tour).getByText('Completed')).toBeInTheDocument();
    expect(within(tour).getByText(/13 steps, about 5 minutes/)).toBeInTheDocument();
    await userEvent.click(within(tour).getByRole('button', { name: 'Replay tour' }));

    expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
  });

  it('lets the member skip the tour for good from the page', async () => {
    const fetchSpy = answerFetch({ [`PATCH ${companyProductTourPath()}`]: new Response(null, { status: 204 }) });
    renderGettingStarted();

    await userEvent.click(screen.getByRole('button', { name: 'I’ll explore on my own' }));

    expect(fetchSpy).toHaveBeenCalledWith(
      companyProductTourPath(),
      expect.objectContaining({ method: 'PATCH', body: JSON.stringify({ variant: 'a' }) }),
    );
    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(companyProjectsPath()));
  });
});
