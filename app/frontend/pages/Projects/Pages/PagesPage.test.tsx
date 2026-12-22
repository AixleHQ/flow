import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import dayjs from 'dayjs';
import { describe, expect, it } from 'vitest';

import { buildPage, buildPageReview } from 'test/factories/page';
import { buildProject } from 'test/factories/project';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import PagesPage from './PagesPage';

const project = buildProject({ id: 7, name: 'Apollo' });
const steps = [
  { id: 501, name: 'Draw the page', workflowName: 'Design', workflowId: 41 },
  { id: 502, name: 'Answer clients', workflowName: 'Support', workflowId: 42 },
];

const inThirtyDays = () => dayjs().add(30, 'day').endOf('day').toISOString();

const renderPages = (props: Record<string, unknown> = {}) =>
  renderAuthedPage(<PagesPage />, {
    props: {
      project,
      pages: [],
      reviews: [],
      available: true,
      unavailableReason: null,
      steps,
      expiryDays: 30,
      ...props,
    },
  });

describe('Projects/Pages/PagesPage', () => {
  it('lists each page with its chat status, owner, version and state, linking to its screen', () => {
    renderPages({
      pages: [
        buildPage({ id: 31, title: 'Pricing page draft', chatStatus: 'working', waiting: 2, ownerName: 'Dana Kim' }),
        buildPage({ id: 32, title: 'Status board', chatEnabled: false, latestVersion: 5, state: 'paused' }),
      ],
    });

    expect(screen.getByRole('heading', { name: 'Pages', level: 1 })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Pricing page draft' })).toHaveAttribute(
      'href',
      '/company/projects/7/pages/31',
    );

    const [, first, second] = screen.getAllByRole('row');
    expect(within(first).getByText('Working · 2 waiting')).toBeInTheDocument();
    expect(within(first).getByText('Dana Kim')).toBeInTheDocument();
    expect(within(first).getByText('v2')).toBeInTheDocument();
    expect(within(first).getByText('Live')).toBeInTheDocument();
    expect(within(second).getByText('Chat off')).toBeInTheDocument();
    expect(within(second).getByText('v5')).toBeInTheDocument();
    expect(within(second).getByText('Paused')).toBeInTheDocument();
  });

  it('shows the empty state when the project has no pages', () => {
    renderPages();

    expect(screen.getByText('No pages yet')).toBeInTheDocument();
  });

  it('says why pages are unavailable and disables New page', () => {
    renderPages({
      available: false,
      unavailableReason: 'Pages are not configured on this installation (no pages domain).',
    });

    expect(screen.getByText('Pages are not available')).toBeInTheDocument();
    expect(screen.getByText('Pages are not configured on this installation (no pages domain).')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'New page' })).toBeDisabled();
  });

  it('offers no New page to a viewer', () => {
    renderPages({ projectPermissions: { canExecute: false, canManage: false } });

    expect(screen.queryByRole('button', { name: 'New page' })).not.toBeInTheDocument();
  });

  it('creates a page with chat on and no setup step', async () => {
    renderPages();

    await userEvent.click(screen.getByRole('button', { name: 'New page' }));
    const dialog = await screen.findByRole('dialog', { name: 'New page' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Title' }), 'Ask us');
    await userEvent.click(within(dialog).getByRole('switch', { name: /^Turn chat on/ }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Create page' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages',
      { title: 'Ask us', brief: '', setup_step_id: null, chat_enabled: true, expires_at: inThirtyDays() },
      expect.anything(),
    );
  });

  it('creates a page whose agent takes its setup from the picked step', async () => {
    renderPages();

    await userEvent.click(screen.getByRole('button', { name: 'New page' }));
    const dialog = await screen.findByRole('dialog', { name: 'New page' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Title' }), 'Launch plan');
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Brief' }), 'For the launch team');
    await userEvent.click(within(dialog).getByRole('combobox', { name: 'Setup step' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Answer clients' }));
    await userEvent.click(within(dialog).getByRole('switch', { name: /^Turn chat on/ }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Create page' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages',
      {
        title: 'Launch plan',
        brief: 'For the launch team',
        setup_step_id: 502,
        chat_enabled: true,
        expires_at: inThirtyDays(),
      },
      expect.anything(),
    );
  });

  it('creates a page that never expires, and lists it so', async () => {
    renderPages({ pages: [buildPage({ title: 'Client portal', expiresAt: null })] });
    const row = screen.getAllByRole('row')[1];
    expect(within(row).getByText('Never')).toBeInTheDocument();
    expect(within(row).getByText('Live')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'New page' }));
    const dialog = await screen.findByRole('dialog', { name: 'New page' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Title' }), 'Handbook');
    await userEvent.click(within(dialog).getByRole('switch', { name: 'Never expires' }));
    await userEvent.click(within(dialog).getByRole('button', { name: 'Create page' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/pages',
      { title: 'Handbook', brief: '', setup_step_id: null, chat_enabled: false, expires_at: 'never' },
      expect.anything(),
    );
  });

  const row = (overrides: Record<string, unknown> = {}) => ({
    ...buildPageReview(overrides),
    reviewedByMe: false,
    visitorReviews: 0,
    visitorVerdict: null,
    ...overrides,
  });

  it('opens on what needs a review, with the task it holds and what visitors said', async () => {
    renderPages({
      pages: [buildPage()],
      reviews: [
        row({ id: 71, pageTitle: 'Pricing page draft', visitorReviews: 1, visitorVerdict: 'needs_changes' }),
        row({ id: 72, pageTitle: 'Onboarding flow', gated: false, boardTaskNumber: null, reviewedByMe: true }),
        row({ id: 60, pageTitle: 'Old landing', state: 'completed', verdict: 'approved' }),
      ],
    });

    expect(screen.getByRole('tab', { name: 'Needs review · 2' })).toHaveAttribute('aria-selected', 'true');
    const [pricing, onboarding] = within(screen.getByRole('list', { name: 'Needs review' })).getAllByRole('listitem');
    expect(
      within(pricing).getByText(/^Version 2 · holds task #12 · 1 visitor review: Needs changes · asked by Dana Kim/),
    ).toBeInTheDocument();
    expect(within(pricing).getByRole('link', { name: 'Review Pricing page draft' })).toHaveAttribute(
      'href',
      '/company/projects/7/reviews/71',
    );
    expect(within(onboarding).getByText('You reviewed it')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('tab', { name: 'Reviewed · 1' }));
    const reviewed = screen.getByRole('list', { name: 'Reviewed' });
    expect(within(reviewed).getByRole('link', { name: 'Old landing' })).toBeInTheDocument();
    expect(within(reviewed).getByText('Approved')).toBeInTheDocument();
  });

  it('opens on the tab the address names, even when nothing is there', () => {
    window.history.pushState({}, '', '/company/projects/7/pages?tab=needs-review');
    try {
      renderPages({ pages: [buildPage()] });
      expect(screen.getByText('Nothing needs a review')).toBeInTheDocument();
    } finally {
      window.history.pushState({}, '', '/');
    }
  });
});
