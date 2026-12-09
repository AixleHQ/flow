import { KeyboardSensor, MouseSensor, TouchSensor } from '@dnd-kit/core';
import type { SyntheticEvent } from 'react';

const CONTROLS = 'button, a, input, select, textarea, [role="button"]';
const HANDLE = '[data-drag-handle]';

// The listeners sit on the whole card, and React bubbles events from portals too: a press inside the
// card's details panel reaches the card, though the panel is rendered elsewhere in the page.
function pressedInside(target: EventTarget | null, card: EventTarget | null): target is Element {
  return target instanceof Element && card instanceof Element && card.contains(target);
}

export function startsOnCard(target: EventTarget | null, card: EventTarget | null): boolean {
  if (!pressedInside(target, card)) return false;
  return target.closest(HANDLE) !== null || target.closest(CONTROLS) === null;
}

export function startsOnHandle(target: EventTarget | null, card: EventTarget | null): boolean {
  return pressedInside(target, card) && target.closest(HANDLE) !== null;
}

const fromCard = (event: SyntheticEvent) => startsOnCard(event.nativeEvent.target, event.currentTarget);
const fromHandle = (event: SyntheticEvent) => startsOnHandle(event.nativeEvent.target, event.currentTarget);

export class CardMouseSensor extends MouseSensor {
  static activators = MouseSensor.activators.map((activator) => ({
    ...activator,
    handler: (...args: Parameters<typeof activator.handler>) => fromCard(args[0]) && activator.handler(...args),
  }));
}

export class CardTouchSensor extends TouchSensor {
  static activators = TouchSensor.activators.map((activator) => ({
    ...activator,
    handler: (...args: Parameters<typeof activator.handler>) => fromCard(args[0]) && activator.handler(...args),
  }));
}

// Space and Enter on the card's other buttons press those buttons; only the handle picks the card up.
export class CardKeyboardSensor extends KeyboardSensor {
  static activators = KeyboardSensor.activators.map((activator) => ({
    ...activator,
    handler: (...args: Parameters<typeof activator.handler>) => fromHandle(args[0]) && activator.handler(...args),
  }));
}
