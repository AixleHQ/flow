import { describe, expect, it } from 'vitest';

import { boardKeyError, boardNameError, deriveBoardKey, keyInput } from './boardKey';

describe('deriveBoardKey', () => {
  it.each([
    ['Design', [], 'DES'],
    ['Dev', [], 'DEV'],
    ['QA', [], 'QA'],
    ['Default', [], 'DEF'],
    ['Ops & Support', [], 'OPS'],
    ['Ops 2', [], 'OPS'],
    ['Q', [], null],
    ['Дизайн', [], null],
    ['Map', [], 'MAP2'],
    ['QA', ['QA'], 'QA2'],
  ])('derives %s (taken %j) as %s, as the server does', (name, taken, key) => {
    expect(deriveBoardKey(name, taken)).toBe(key);
  });

  it('gives up once every digit is taken', () => {
    expect(deriveBoardKey('Dev', ['DEV', 'DEV2', 'DEV3', 'DEV4', 'DEV5', 'DEV6', 'DEV7', 'DEV8', 'DEV9'])).toBeNull();
  });
});

describe('keyInput', () => {
  it('keeps upper-case letters and digits, five at most', () => {
    expect(keyInput('de-v 2xyz')).toBe('DEV2X');
  });
});

describe('boardKeyError', () => {
  const others = [{ key: 'DEV', name: 'Dev' }];

  it('names the format, the reserved key and the board that holds a key', () => {
    expect(boardKeyError('D', others)).toBe('Use 2–5 letters or digits.');
    expect(boardKeyError('MAP', others)).toBe('MAP is reserved.');
    expect(boardKeyError('DEV', others)).toBe('DEV is already used by Dev.');
    expect(boardKeyError('QA', others)).toBeNull();
  });
});

describe('boardNameError', () => {
  it('requires a name and names the board that has it, whatever the case', () => {
    expect(boardNameError('  ', [])).toBe('Name is required.');
    expect(boardNameError(' dev ', [{ name: 'Dev' }])).toBe('Dev already exists. Pick another name.');
    expect(boardNameError('QA', [{ name: 'Dev' }])).toBeNull();
  });
});
