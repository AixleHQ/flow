import { describe, expect, it } from 'vitest';

import { startsOnCard, startsOnHandle } from './cardSensors';

const card = () => {
  const root = document.createElement('div');
  const handle = document.createElement('button');
  handle.dataset.dragHandle = '';
  const handleIcon = document.createElement('span');
  handle.append(handleIcon);
  const name = document.createElement('div');
  const button = document.createElement('button');
  const buttonLabel = document.createElement('span');
  button.append(buttonLabel);
  root.append(handle, name, button);
  return { root, handle, handleIcon, name, button, buttonLabel };
};

describe('startsOnCard', () => {
  it('picks the card up from its text or its handle', () => {
    const { root, name, handle, handleIcon } = card();
    expect(startsOnCard(name, root)).toBe(true);
    expect(startsOnCard(handle, root)).toBe(true);
    expect(startsOnCard(handleIcon, root)).toBe(true);
  });

  it('leaves a press on one of its buttons to the button', () => {
    const { root, button, buttonLabel } = card();
    expect(startsOnCard(button, root)).toBe(false);
    expect(startsOnCard(buttonLabel, root)).toBe(false);
  });

  it('ignores a press that only bubbled to the card, as from its details panel', () => {
    const { root } = card();
    expect(startsOnCard(document.createElement('div'), root)).toBe(false);
  });
});

describe('startsOnHandle', () => {
  it('lets only the handle start a keyboard move', () => {
    const { root, handle, name, button } = card();
    expect(startsOnHandle(handle, root)).toBe(true);
    expect(startsOnHandle(name, root)).toBe(false);
    expect(startsOnHandle(button, root)).toBe(false);
  });
});
