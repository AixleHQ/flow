import { driver } from 'driver.js';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { createDriverHighlighter, type Highlight } from './highlighter';

// jsdom has no layout, so the real driver.js cannot draw here: the fake records what the highlighter asks of it.
vi.mock('driver.js', () => ({
  driver: vi.fn(() => ({ highlight: vi.fn(), refresh: vi.fn(), destroy: vi.fn() })),
}));

interface FakeDriver {
  highlight: ReturnType<typeof vi.fn>;
  refresh: ReturnType<typeof vi.fn>;
  destroy: ReturnType<typeof vi.fn>;
}

const drivers = () => vi.mocked(driver).mock.results.map((result) => result.value as unknown as FakeDriver);
const lastDriver = () => drivers().at(-1) as FakeDriver;

const step = (overrides: Partial<Highlight> = {}): Highlight => ({
  title: 'Name it after a company',
  description: 'Type a company name.',
  interactive: true,
  actions: [],
  ...overrides,
});

const settled = (target: Element, type: 'transitionend' | 'animationend' = 'transitionend') =>
  target.dispatchEvent(new Event(type, { bubbles: true }));

describe('createDriverHighlighter', () => {
  const highlighter = createDriverHighlighter();
  const drawer = document.createElement('section');
  const form = document.createElement('form');
  const input = document.createElement('input');
  const elsewhere = document.createElement('div');

  beforeEach(() => {
    vi.useFakeTimers();
    vi.mocked(driver).mockClear();
    form.append(input);
    drawer.append(form);
    document.body.append(drawer, elsewhere);
  });

  afterEach(() => {
    highlighter.clear();
    drawer.remove();
    elsewhere.remove();
    vi.useRealTimers();
  });

  it('measures the target again once a transition of one of its ancestors ends', () => {
    highlighter.show(step({ element: form }));

    settled(drawer);

    expect(lastDriver().refresh).toHaveBeenCalledTimes(1);
  });

  it('measures the target again once an animation of the target itself ends', () => {
    highlighter.show(step({ element: form }));

    settled(form, 'animationend');

    expect(lastDriver().refresh).toHaveBeenCalledTimes(1);
  });

  it('ignores transitions elsewhere on the page and inside the target', () => {
    highlighter.show(step({ element: form }));

    settled(elsewhere);
    settled(input);

    expect(lastDriver().refresh).not.toHaveBeenCalled();
  });

  it('stops following a target once the step is cleared or replaced', () => {
    highlighter.show(step({ element: form }));
    const first = lastDriver();
    highlighter.show(step({ element: elsewhere }));
    const second = lastDriver();
    highlighter.clear();

    settled(drawer);
    settled(elsewhere);
    vi.runAllTimers();

    expect(first.refresh).not.toHaveBeenCalled();
    expect(second.refresh).not.toHaveBeenCalled();
  });

  it('measures the target once more after a while, for a transition that never reports its end', () => {
    highlighter.show(step({ element: form }));

    vi.advanceTimersByTime(499);
    expect(lastDriver().refresh).not.toHaveBeenCalled();
    vi.advanceTimersByTime(1);
    expect(lastDriver().refresh).toHaveBeenCalledTimes(1);
    vi.runAllTimers();
    expect(lastDriver().refresh).toHaveBeenCalledTimes(1);
  });

  it('follows nothing for a centred popover without a target', () => {
    highlighter.show(step());

    settled(drawer);
    vi.runAllTimers();

    expect(lastDriver().refresh).not.toHaveBeenCalled();
  });

  it('places the popover on the side the step asks for', () => {
    highlighter.show(step({ element: form, side: 'left' }));

    expect(lastDriver().highlight).toHaveBeenCalledWith({
      element: form,
      popover: { title: 'Name it after a company', description: 'Type a company name.', side: 'left' },
    });
  });
});
