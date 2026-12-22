import { describe, expect, it } from 'vitest';

import { anchorLabel, frameEventFrom, noteFromCanvas } from './canvasMessages';

describe('noteFromCanvas', () => {
  it('turns a comment into a note on its place, keeping only the known anchor keys', () => {
    expect(
      noteFromCanvas({
        type: 'flow:canvas',
        kind: 'comment',
        label: 'question',
        text: '  Why this price?  ',
        anchor: { selector: '#price', flow_id: 'price', quote: '$49', prefix: '', node: 42, onclick: 'x' },
      }),
    ).toEqual({
      label: 'question',
      text: 'Why this price?',
      anchor: { selector: '#price', flow_id: 'price', quote: '$49' },
    });
  });

  it('drops a comment with an unknown label, no place, or no words where words are needed', () => {
    const anchor = { selector: '#price' };
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'comment', label: 'love', text: 'x', anchor })).toBeNull();
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'comment', label: 'change', text: 'x', anchor: {} })).toBeNull();
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'comment', label: 'change', text: ' ', anchor })).toBeNull();
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'comment', label: 'like', text: '', anchor })).toEqual({
      label: 'like',
      text: '',
      anchor,
    });
  });

  it('turns the toolkit calls into notes that point at no place', () => {
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'send', text: 'Use the blue one' })).toEqual({
      label: 'change',
      text: 'Use the blue one',
      anchor: null,
    });
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'choose', option: 'Plan B' })).toEqual({
      label: 'like',
      text: 'Chose: Plan B',
      anchor: null,
    });
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'set', name: 'columns', value: 3 })).toEqual({
      label: 'change',
      text: 'Set columns = 3',
      anchor: null,
    });
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'set', name: 'mode', value: { nested: true } })).toEqual({
      label: 'change',
      text: 'Set mode = ',
      anchor: null,
    });
  });

  it('caps the text and the quote', () => {
    const note = noteFromCanvas({
      type: 'flow:canvas',
      kind: 'comment',
      label: 'change',
      text: 'a'.repeat(5000),
      anchor: { quote: 'q'.repeat(1500) },
    });

    expect(note?.text).toHaveLength(4000);
    expect(note?.anchor?.quote).toHaveLength(1000);
  });

  it('ignores anything that is not a canvas message', () => {
    expect(noteFromCanvas(null)).toBeNull();
    expect(noteFromCanvas('flow:canvas')).toBeNull();
    expect(noteFromCanvas({ type: 'flow:review', kind: 'send', text: 'hi' })).toBeNull();
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'navigate', text: 'hi' })).toBeNull();
    expect(noteFromCanvas({ type: 'flow:canvas', kind: 'send', text: 42 })).toBeNull();
  });
});

describe('frameEventFrom', () => {
  const open = (url: unknown) => frameEventFrom({ type: 'flow:canvas', kind: 'open', url }, 'https://flow.test');

  it('tells a link to Flow from a link to another site', () => {
    expect(open('https://flow.test/legal')).toEqual({ kind: 'open', url: 'https://flow.test/legal', external: false });
    expect(open('https://example.com/a')).toEqual({ kind: 'open', url: 'https://example.com/a', external: true });
  });

  it('takes web links only', () => {
    expect(open('javascript:alert(1)')).toBeNull();
    expect(open('data:text/html,x')).toBeNull();
    expect(open('/legal')).toBeNull();
    expect(open(7)).toBeNull();
  });
});

describe('anchorLabel', () => {
  it('quotes the text a note points at, unless the page already quoted it', () => {
    expect(anchorLabel({ quote: 'Choose a plan' })).toBe('“Choose a plan”');
    expect(anchorLabel({ quote: '“Arrives a few days after roasting.”' })).toBe('“Arrives a few days after roasting.”');
    expect(anchorLabel({ flow_id: 'pricing' })).toBe('pricing');
  });
});
