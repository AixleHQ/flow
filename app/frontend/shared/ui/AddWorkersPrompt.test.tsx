import '@testing-library/jest-dom/vitest';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildSharedUser } from 'test/factories/sharedProps';
import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import { type AddWorkers, AddWorkersPrompt } from './AddWorkersPrompt';

const DAY = 24 * 60 * 60 * 1000;

const show = (prompt: AddWorkers | null, userId = 1) =>
  renderAuthedPage(<AddWorkersPrompt prompt={prompt} />, { props: { currentUser: buildSharedUser({ id: userId }) } });

describe('AddWorkersPrompt', () => {
  beforeEach(() => {
    localStorage.clear();
    vi.restoreAllMocks();
  });

  it('UC-5.1: sends an admin who pays by card to the Workers field in Settings → General', () => {
    show({ kind: 'card' });

    expect(screen.getByText('Need more hands? Add a worker and the next session starts now.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Add a worker' })).toHaveAttribute(
      'href',
      '/company/settings?focus=workers',
    );
  });

  it('UC-5.2, UC-5.3, UC-5.7: shows nothing when the server suggests nothing', () => {
    show(null);

    expect(screen.queryByRole('region', { name: 'Add workers' })).not.toBeInTheDocument();
  });

  it('UC-5.4: sends an admin on the free trial to Billing to add a card', () => {
    show({ kind: 'trial' });

    expect(screen.getByText('The trial runs one worker. Add a card to run more at once.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Add a card' })).toHaveAttribute('href', '/company/settings/billing');
  });

  it('UC-5.5: sends an admin paying through AWS Marketplace to the listing', () => {
    show({ kind: 'aws_marketplace', listingUrl: 'https://aws.amazon.com/marketplace/pp/flow' });

    expect(screen.getByText('Add workers in your AWS Marketplace subscription.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open AWS Marketplace' })).toHaveAttribute(
      'href',
      'https://aws.amazon.com/marketplace/pp/flow',
    );
  });

  it('UC-5.6: asks anyone but an owner to ask an owner, with nothing to press', () => {
    show({ kind: 'ask_owner' });

    expect(screen.getByText('Ask an owner to add workers.')).toBeInTheDocument();
    expect(screen.queryByRole('link')).not.toBeInTheDocument();
  });

  it('UC-5.12: does not promise that the next session starts now when the waits are in the past', () => {
    renderAuthedPage(<AddWorkersPrompt prompt={{ kind: 'card' }} lookingBack />, {
      props: { currentUser: buildSharedUser({ id: 1 }) },
    });

    expect(screen.getByText('Need more hands? With more workers, fewer sessions wait.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Add a worker' })).toBeInTheDocument();
  });

  it('carries a second line when the page has one', () => {
    renderAuthedPage(<AddWorkersPrompt prompt={{ kind: 'card' }} detail="5 sessions are waiting" />);

    expect(screen.getByRole('region', { name: 'Add workers' })).toHaveTextContent('5 sessions are waiting');
  });

  it('UC-5.8: hidden, it stays hidden from that person for 7 days and still shows to another', async () => {
    const { unmount: leave } = show({ kind: 'card' });
    await userEvent.click(screen.getByRole('button', { name: 'Hide for 7 days' }));
    expect(screen.queryByText(/Need more hands/)).not.toBeInTheDocument();
    leave();

    const now = Date.now();
    vi.spyOn(Date, 'now').mockReturnValue(now + DAY);
    const { unmount: leaveNextDay } = show({ kind: 'card' });
    expect(screen.queryByText(/Need more hands/)).not.toBeInTheDocument();
    leaveNextDay();

    const { unmount: otherLeaves } = show({ kind: 'card' }, 2);
    expect(screen.getByText(/Need more hands/)).toBeInTheDocument();
    otherLeaves();

    vi.spyOn(Date, 'now').mockReturnValue(now + 8 * DAY);
    show({ kind: 'card' });
    expect(screen.getByText(/Need more hands/)).toBeInTheDocument();
  });
});
