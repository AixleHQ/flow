import { describe, expect, it } from 'vitest';

import { chatTextFromCanvas } from './canvasChat';

describe('chatTextFromCanvas', () => {
  it('turns the canvas controls into chat text', () => {
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'send', text: '  Make it blue ' })).toBe('Make it blue');
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'choose', option: 'Option B' })).toBe('Chose: Option B');
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'set', name: 'zoom', value: 2 })).toBe('Set zoom = 2');
  });

  it('ignores comments, other messages and empty controls', () => {
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'comment', label: 'change', text: 'x' })).toBeNull();
    expect(chatTextFromCanvas({ type: 'other', kind: 'send', text: 'x' })).toBeNull();
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'send', text: '   ' })).toBeNull();
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'set', name: '', value: 1 })).toBeNull();
    expect(chatTextFromCanvas('flow:canvas')).toBeNull();
  });

  it('caps the text', () => {
    expect(chatTextFromCanvas({ type: 'flow:canvas', kind: 'send', text: 'a'.repeat(5000) })).toHaveLength(4000);
  });
});
