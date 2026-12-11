import '@testing-library/jest-dom/vitest';
import { Radio, Switch } from '@mantine/core';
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

  it('does not toggle a switch when its label contains the icon', async () => {
    render(<Switch label={<InfoHint label="Switch hint" />} />);
    const control = screen.getByRole('switch');

    // jsdom skips label activation for a target with tabindex, so assert the default is cancelled too.
    const notCancelled = fireEvent.click(screen.getByRole('img', { name: 'Switch hint' }));

    expect(notCancelled).toBe(false);
    expect(control).not.toBeChecked();
  });

  it('does not select a radio when its label contains the icon', async () => {
    render(<Radio label={<InfoHint label="Radio hint" />} value="a" />);
    const control = screen.getByRole('radio');

    // jsdom skips label activation for a target with tabindex, so assert the default is cancelled too.
    const notCancelled = fireEvent.click(screen.getByRole('img', { name: 'Radio hint' }));

    expect(notCancelled).toBe(false);
    expect(control).not.toBeChecked();
  });

  it('still opens on a touch tap inside a switch label', async () => {
    render(<Switch label={<InfoHint label="Switch tap hint" />} />);
    const icon = screen.getByRole('img', { name: 'Switch tap hint' });

    fireEvent.pointerDown(icon, { pointerType: 'touch' });
    fireEvent.click(icon);

    expect(await screen.findByRole('tooltip')).toHaveTextContent('Switch tap hint');
    expect(screen.getByRole('switch')).not.toBeChecked();
  });

  it('stacks the icon above the overlaid switch input', () => {
    render(<Switch label={<InfoHint label="Stack hint" />} />);

    const style = screen.getByRole('img', { name: 'Stack hint' }).style;

    expect(style.position).toBe('relative');
    expect(style.zIndex).toBe('1');
  });
});
