import { type Driver, driver } from 'driver.js';

import 'driver.js/dist/driver.css';

import classes from './productTour.module.css';

export type PopoverSide = 'top' | 'right' | 'bottom' | 'left';

export interface HighlightAction {
  label: string;
  onClick: () => void;
}

/** One popover of the tour: a mask with a cut-out around `element`, or a centred popover without one. */
export interface Highlight {
  element?: Element;
  title: string;
  description: string;
  /** Where the popover sits against the element; driver.js picks a side when absent. */
  side?: PopoverSide;
  /** The highlighted element takes clicks; everything else under the mask does not. */
  interactive: boolean;
  /** The primary button (Next, Finish); none on a step the member advances by clicking. */
  primary?: HighlightAction;
  /** Shown left of the primary button. */
  actions: HighlightAction[];
  /** "3 of 18", next to the title. */
  progress?: string;
  /** The close button in the corner. It pauses the tour; finishing it for good lives on Getting started. */
  onClose?: () => void;
}

/** What the tour draws with. Driver.js in the app; tests pass a fake. */
export interface TourHighlighter {
  show(highlight: Highlight): void;
  clear(): void;
}

function button(label: string, onClick: () => void, className: string): HTMLButtonElement {
  const element = document.createElement('button');
  element.type = 'button';
  element.textContent = label;
  element.className = className;
  element.addEventListener('click', onClick);
  return element;
}

const SETTLE_FALLBACK_MS = 500;

// Driver.js draws one step at a time here: the step order, page changes and
// progress belong to ProductTourProvider, so the library stays replaceable.
export function createDriverHighlighter(): TourHighlighter {
  let instance: Driver | null = null;
  let tracking: AbortController | null = null;
  let fallback: ReturnType<typeof setTimeout> | undefined;

  const stopTracking = () => {
    tracking?.abort();
    tracking = null;
    clearTimeout(fallback);
  };

  // Driver.js measures the target again only on resize and scroll. A target that is still sliding in,
  // such as a form in a drawer (a `transform`, which its ResizeObserver does not see), would keep its
  // cut-out where it started, off-screen (#416). A transition that never fires its end event
  // (interrupted, or none at all) is covered by the timer.
  const followTarget = (current: Driver, element: Element) => {
    tracking = new AbortController();
    const refreshWhenSettled = (event: Event) => {
      if (event.target instanceof Node && event.target.contains(element)) current.refresh();
    };
    const options = { capture: true, signal: tracking.signal };
    document.addEventListener('transitionend', refreshWhenSettled, options);
    document.addEventListener('animationend', refreshWhenSettled, options);
    fallback = setTimeout(() => current.refresh(), SETTLE_FALLBACK_MS);
  };

  return {
    show({ element, title, description, side, interactive, primary, actions, progress, onClose }) {
      stopTracking();
      instance?.destroy();
      instance = driver({
        allowClose: false,
        allowKeyboardControl: false,
        overlayClickBehavior: 'none',
        disableActiveInteraction: !interactive,
        stagePadding: 6,
        stageRadius: 8,
        popoverClass: classes.popover,
        showButtons: [],
        onPopoverRender: (popover) => {
          popover.footer.style.display = 'flex';
          if (progress) {
            popover.progress.textContent = progress;
            popover.progress.style.display = 'block';
          }
          if (onClose) {
            const close = button('×', onClose, classes.closeButton);
            close.setAttribute('aria-label', 'Pause tour');
            close.title = 'Pause tour';
            popover.wrapper.append(close);
          }
          popover.footerButtons.replaceChildren(
            ...actions.map((action) => button(action.label, action.onClick, classes.secondaryButton)),
            ...(primary ? [button(primary.label, primary.onClick, classes.primaryButton)] : []),
          );
        },
      });
      instance.highlight({ element, popover: { title, description, side } });
      if (element) followTarget(instance, element);
    },
    clear() {
      stopTracking();
      instance?.destroy();
      instance = null;
    },
  };
}
