import '@testing-library/jest-dom/vitest';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { act, screen, userEvent } from 'test/renderPage';

import { registerPreloadErrorReload } from 'shared/lib/preloadErrorReload';

import { handleBootFailure } from './bootFailure';

const RELOAD_AT_KEY = 'vitePreloadReloadedAt';

const dispatchPreloadError = () => {
  act(() => {
    window.dispatchEvent(new Event('vite:preloadError', { cancelable: true }));
  });
};

const failBoot = (error: Error) => {
  act(() => {
    expect(() => handleBootFailure(error)).toThrow(error);
  });
};

describe('handleBootFailure', () => {
  let unregister: () => void;
  let reloadSpy: ReturnType<typeof vi.fn>;
  let container: HTMLDivElement;
  const error = new Error('Page not found: Workspaces/NewPage');

  beforeEach(() => {
    window.sessionStorage.clear();
    reloadSpy = vi.fn();
    Object.defineProperty(window, 'location', {
      configurable: true,
      value: { ...window.location, reload: reloadSpy },
    });
    container = document.createElement('div');
    container.id = 'app';
    document.body.appendChild(container);
  });

  afterEach(() => {
    unregister?.();
    container.remove();
  });

  it("offers a reload when the first page's script still fails after a reload", async () => {
    window.sessionStorage.setItem(RELOAD_AT_KEY, String(Date.now()));
    unregister = registerPreloadErrorReload();
    dispatchPreloadError();

    failBoot(error);

    expect(screen.getByRole('alert')).toHaveTextContent('Part of the page failed to load');
    await userEvent.click(screen.getByRole('button', { name: 'Reload' }));
    expect(reloadSpy).toHaveBeenCalledTimes(1);
  });

  it('shows nothing while the automatic reload is under way, even when a second chunk fails', () => {
    unregister = registerPreloadErrorReload();
    dispatchPreloadError();
    dispatchPreloadError();
    expect(reloadSpy).toHaveBeenCalledTimes(1);

    failBoot(error);

    expect(container).toBeEmptyDOMElement();
  });

  it('leaves a failure that is not about a chunk alone', () => {
    unregister = registerPreloadErrorReload();

    failBoot(error);

    expect(container).toBeEmptyDOMElement();
  });
});
