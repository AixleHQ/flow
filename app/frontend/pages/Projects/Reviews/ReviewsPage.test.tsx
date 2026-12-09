import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import type { PageReview } from '@/types/generated';
import { buildPageReview } from 'test/factories/page';
import { buildProject } from 'test/factories/project';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import ReviewsPage from './ReviewsPage';

const project = buildProject({ id: 7, name: 'Apollo' });

const row = (overrides: Partial<PageReview> & { reviewedByMe?: boolean } = {}) => ({
  reviewedByMe: false,
  ...buildPageReview(overrides),
});

const reviews = [
  row({ id: 71, pageTitle: 'Pricing page draft', sessionId: 9001, submissionsCount: 2 }),
  row({
    id: 72,
    pageTitle: 'Onboarding flow',
    sessionId: 9001,
    gated: false,
    mode: 'interactive',
    boardTaskNumber: null,
    reviewedByMe: true,
  }),
  row({ id: 73, pageTitle: 'Release notes', sessionId: null, stepName: null, boardTaskNumber: null, gated: false }),
  row({ id: 60, pageTitle: 'Old landing', state: 'completed', verdict: 'approved', sessionId: 8000 }),
];

describe('Projects/Reviews/ReviewsPage', () => {
  it('groups the open reviews by the session that opened them', () => {
    renderAuthedPage(<ReviewsPage />, { props: { project, reviews } });

    expect(screen.getByRole('tab', { name: 'Open (3)' })).toHaveAttribute('aria-selected', 'true');
    const session = screen.getByRole('list', { name: 'Session #9001' });
    const [pricing, onboarding] = within(session).getAllByRole('listitem');
    expect(within(pricing).getByRole('link', { name: 'Pricing page draft' })).toHaveAttribute(
      'href',
      '/company/projects/7/reviews/71',
    );
    expect(within(pricing).getByText(/Draw the page · Task #12 New pricing · Opened by Dana Kim/)).toBeInTheDocument();
    expect(within(pricing).getByText('2 responses')).toBeInTheDocument();
    expect(within(pricing).getByText('Holds task #12')).toBeInTheDocument();
    expect(within(onboarding).getByText('You reviewed it')).toBeInTheDocument();
    expect(within(onboarding).queryByText(/Holds task/)).not.toBeInTheDocument();

    const loose = screen.getByRole('list', { name: 'No session' });
    expect(within(loose).getByRole('link', { name: 'Release notes' })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Old landing' })).not.toBeInTheDocument();
  });

  it('hides what I have reviewed when "Not reviewed by me" is on', async () => {
    renderAuthedPage(<ReviewsPage />, { props: { project, reviews } });

    await userEvent.click(screen.getByRole('switch', { name: 'Not reviewed by me' }));

    expect(screen.getByRole('link', { name: 'Pricing page draft' })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Onboarding flow' })).not.toBeInTheDocument();
  });

  it('shows only completed reviews, with their verdict, on the Completed tab', async () => {
    renderAuthedPage(<ReviewsPage />, { props: { project, reviews } });

    await userEvent.click(screen.getByRole('tab', { name: 'Completed (1)' }));

    expect(screen.getByRole('link', { name: 'Old landing' })).toBeInTheDocument();
    expect(screen.getByText('Approved')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Pricing page draft' })).not.toBeInTheDocument();
    expect(screen.queryByRole('switch', { name: 'Not reviewed by me' })).not.toBeInTheDocument();
  });

  it('says so when nothing is open', () => {
    renderAuthedPage(<ReviewsPage />, { props: { project, reviews: [] } });

    expect(screen.getByText('No open reviews')).toBeInTheDocument();
  });
});
