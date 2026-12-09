import { type PointerEvent, useEffect, useRef, useState } from 'react';

const OPEN_DELAY_MS = 120;
const CLOSE_DELAY_MS = 200;
// Closing returns focus to the trigger, and that focus must not open the panel straight back.
const REFOCUS_GRACE_MS = 300;

const isHoverPointer = (event: PointerEvent) => event.pointerType === 'mouse' || event.pointerType === 'pen';

/**
 * A details panel that follows a mouse: it opens on hover and closes shortly after the pointer
 * leaves, so the pointer can cross the gap into the panel. A touch screen has no hover, so a tap
 * opens it and pins it until the next tap. Focus from the keyboard opens it too, and Enter pins it.
 */
export function useHoverPopover() {
  const [hovered, setHovered] = useState(false);
  const [pinned, setPinned] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  // Not every browser's click event reports a pointer type, so the press before it says whether the
  // click came from a mouse (hover already handled it) or from a finger or the keyboard.
  const pressedWith = useRef('');
  const closedAt = useRef(0);

  useEffect(() => () => clearTimeout(timer.current), []);

  const cancel = () => clearTimeout(timer.current);
  const schedule = (next: boolean, delay: number) => {
    cancel();
    timer.current = setTimeout(() => setHovered(next), delay);
  };

  const close = () => {
    cancel();
    closedAt.current = Date.now();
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
      onPointerEnter: (event: PointerEvent) => isHoverPointer(event) && schedule(true, OPEN_DELAY_MS),
      onPointerLeave: (event: PointerEvent) => isHoverPointer(event) && schedule(false, CLOSE_DELAY_MS),
      onPointerDown: (event: PointerEvent) => {
        pressedWith.current = event.pointerType;
      },
      onClick: () => {
        const byMouse = pressedWith.current === 'mouse' || pressedWith.current === 'pen';
        pressedWith.current = '';
        if (!byMouse) togglePin();
      },
      onFocus: () => {
        if (Date.now() - closedAt.current > REFOCUS_GRACE_MS) schedule(true, 0);
      },
      onBlur: () => schedule(false, CLOSE_DELAY_MS),
    },
    dropdownProps: {
      onPointerEnter: (event: PointerEvent) => isHoverPointer(event) && cancel(),
      onPointerLeave: (event: PointerEvent) => isHoverPointer(event) && schedule(false, CLOSE_DELAY_MS),
      onFocus: cancel,
      onBlur: () => schedule(false, CLOSE_DELAY_MS),
    },
  };
}
