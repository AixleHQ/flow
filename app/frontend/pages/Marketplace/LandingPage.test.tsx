import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import MarketplaceLandingPage from './LandingPage';

const SUBSCRIPTIONS_URL = 'https://aws.amazon.com/marketplace/library';
const EXPRESS_ACCOUNT_URL = 'https://expresscheckout.marketplace.aws.com/subscriptions';

const render = (expressAccountUrl: string | null = null) =>
  renderPage(<MarketplaceLandingPage />, { props: { subscriptionsUrl: SUBSCRIPTIONS_URL, expressAccountUrl } });

describe('MarketplaceLandingPage', () => {
  it('sends a visitor back to their AWS subscription', () => {
    render();

    expect(screen.getByRole('link', { name: 'Go to AWS Marketplace' })).toHaveAttribute('href', SUBSCRIPTIONS_URL);
    expect(screen.queryByRole('link', { name: 'Go to My Account' })).not.toBeInTheDocument();
  });

  // Such a buyer has no AWS console: their way back is Set up product in My Account.
  it('also sends an Express Checkout buyer to My Account, where the listing is sold that way', () => {
    render(EXPRESS_ACCOUNT_URL);

    expect(screen.getByText(/Set up product/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Go to My Account' })).toHaveAttribute('href', EXPRESS_ACCOUNT_URL);
    expect(screen.getByRole('link', { name: 'Go to AWS Marketplace' })).toHaveAttribute('href', SUBSCRIPTIONS_URL);
  });

  it('offers sign-in to whoever already finished', () => {
    render();

    expect(screen.getByRole('link', { name: 'Sign in' })).toHaveAttribute('href', '/login');
  });
});
