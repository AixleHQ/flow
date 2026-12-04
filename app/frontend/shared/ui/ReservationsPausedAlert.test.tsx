import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import { ReservationsPausedAlert } from './ReservationsPausedAlert';

describe('ReservationsPausedAlert', () => {
  it('says the reservations are paused and what every project gets instead', () => {
    renderPage(<ReservationsPausedAlert reserved={8} workers={4} />, { props: {} });

    const alert = screen.getByRole('alert');
    expect(alert).toHaveTextContent('Project reservations are paused');
    expect(alert).toHaveTextContent('Projects reserve 8 workers, more than the company’s 4 workers');
    expect(alert).toHaveTextContent('every project shares the 4 workers');
  });

  it('counts a single worker in the singular', () => {
    renderPage(<ReservationsPausedAlert reserved={3} workers={1} />, { props: {} });

    expect(screen.getByRole('alert')).toHaveTextContent('more than the company’s 1 worker.');
  });
});
