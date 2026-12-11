import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { act, fireEvent, renderPage as render, screen, userEvent } from 'test/renderPage';

import { InfoHint } from './InfoHint';

describe('InfoHint', () => {
  it('shows the hint in a Mantine tooltip on hover', async () => {
    render(<InfoHint label="The AI model that executes this session" />);

    await userEvent.hover(screen.getByRole('img', { name: 'The AI model that executes this session' }));

    expect(await screen.findByRole('tooltip')).toHaveTextContent('The AI model that executes this session');
  });

  it('shows the hint when focused from the keyboard', async () => {
    render(<InfoHint label="Waits for these sessions before starting" />);

    act(() => screen.getByRole('img').focus());

    expect(await screen.findByRole('tooltip')).toHaveTextContent('Waits for these sessions before starting');
  });

  it('stays open after a tap and closes on a tap outside', async () => {
    render(<InfoHint label="Tap hint" />);
    const icon = screen.getByRole('img', { name: 'Tap hint' });

    fireEvent.pointerDown(icon, { pointerType: 'touch' });
    fireEvent.pointerEnter(icon, { pointerType: 'touch' });
    fireEvent.pointerLeave(icon, { pointerType: 'touch' });
    fireEvent.mouseLeave(icon);
    act(() => icon.focus());
    fireEvent.click(icon);

    expect(await screen.findByRole('tooltip')).toHaveTextContent('Tap hint');

    fireEvent.pointerDown(document.body, { pointerType: 'touch' });

    await vi.waitFor(() => expect(screen.queryByRole('tooltip')).not.toBeInTheDocument());
  });
});
