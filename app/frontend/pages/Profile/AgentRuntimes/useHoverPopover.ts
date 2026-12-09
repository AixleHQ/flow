import { useEffect, useRef, useState } from 'react';

const OPEN_DELAY_MS = 120;
const CLOSE_DELAY_MS = 200;

/**
 * A details panel that opens on hover or focus and closes shortly after the pointer or focus
 * leaves, so the pointer can cross the gap into the panel. A click pins it open, which is the only
 * way to open it on a touch screen, where there is no hover.
 */
export function useHoverPopover() {
  const [hovered, setHovered] = useState(false);
  const [pinned, setPinned] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  useEffect(() => () => clearTimeout(timer.current), []);

  const cancel = () => clearTimeout(timer.current);
  const schedule = (next: boolean, delay: number) => {
    cancel();
    timer.current = setTimeout(() => setHovered(next), delay);
  };

  const close = () => {
    cancel();
    setHovered(false);
    setPinned(false);
  };

  const togglePin = () => {
    if (pinned) {
      close();
      return;
    }
    cancel();
    setHovered(true);
    setPinned(true);
  };

  return {
    opened: hovered || pinned,
    pinned,
    close,
    targetProps: {
      onMouseEnter: () => schedule(true, OPEN_DELAY_MS),
      onMouseLeave: () => schedule(false, CLOSE_DELAY_MS),
      onFocus: () => schedule(true, 0),
      onBlur: () => schedule(false, CLOSE_DELAY_MS),
      onClick: togglePin,
    },
    dropdownProps: {
      onMouseEnter: cancel,
      onMouseLeave: () => schedule(false, CLOSE_DELAY_MS),
      onFocus: cancel,
      onBlur: () => schedule(false, CLOSE_DELAY_MS),
    },
  };
}
