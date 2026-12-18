import { describe, expect, it } from 'vitest';

import { searchedNumber } from './boardText';

describe('searchedNumber', () => {
  it('reads a task number typed with or without its #', () => {
    expect(searchedNumber('#485')).toBe(485);
    expect(searchedNumber(' 12 ')).toBe(12);
  });

  it('reads nothing from a search for words', () => {
    expect(searchedNumber('invoice #4')).toBeNull();
    expect(searchedNumber('#')).toBeNull();
  });
});
