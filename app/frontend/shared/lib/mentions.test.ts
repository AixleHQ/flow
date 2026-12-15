import { describe, expect, it } from 'vitest';

import {
  mentionQueryAt,
  mentionsAsLinks,
  mentionToken,
  nameMatches,
  nameMatchRanges,
  parseMentionHref,
  scanMentions,
} from './mentions';

describe('mentions', () => {
  it('writes a token the server reads, keeping brackets out of the name', () => {
    expect(mentionToken('user', 12, 'Ana Ruiz')).toBe('@[Ana Ruiz](user:12)');
    expect(mentionToken('team', 3, 'Design [web]')).toBe('@[Design  web](team:3)');
  });

  it('turns each mention into a link a markdown renderer can draw, and reads it back', () => {
    const body = 'Hi @[Ana Ruiz](user:12) and @[Design](team:3), see [docs](https://x.dev)';

    expect(mentionsAsLinks(body)).toBe('Hi [Ana Ruiz](user:12) and [Design](team:3), see [docs](https://x.dev)');
    expect(parseMentionHref('team:3')).toEqual({ kind: 'team', id: 3 });
    expect(parseMentionHref('https://x.dev')).toBeNull();
  });

  it('finds the @query being typed before the caret, and nothing elsewhere', () => {
    expect(mentionQueryAt('Ping @an', 8)).toEqual({ query: 'an', from: 5 });
    expect(mentionQueryAt('Ping @ana ru', 12)).toEqual({ query: 'ana ru', from: 5 });
    expect(mentionQueryAt('@', 1)).toEqual({ query: '', from: 0 });
    expect(mentionQueryAt('mail me at a@b.co', 17)).toBeNull();
    expect(mentionQueryAt('Ping @ana and more', 18)).toBeNull();
  });

  it('matches a query against the starts of a name’s words', () => {
    expect(nameMatches('Ana Ruiz', 'ru')).toBe(true);
    expect(nameMatches('Ana Ruiz', 'ana r')).toBe(true);
    expect(nameMatches('Ana Ruiz', 'uiz')).toBe(false);
    expect(nameMatches('Ana Ruiz', '')).toBe(true);
  });

  it('finds each token with where it sits', () => {
    expect(scanMentions('Hi @[Ana Ruiz](user:12), @[x](user:0) and @[Design](team:3)')).toEqual([
      { from: 3, to: 23, kind: 'user', id: 12, label: 'Ana Ruiz' },
      { from: 42, to: 59, kind: 'team', id: 3, label: 'Design' },
    ]);
  });

  it('marks where each word of the query matched a name, in order', () => {
    expect(nameMatchRanges('Ana Ruiz', 'ru')).toEqual([4, 6]);
    expect(nameMatchRanges('Ana Ruiz', 'ru an')).toEqual([0, 2, 4, 6]);
    expect(nameMatchRanges('Ana Ruiz', '')).toEqual([]);
  });
});
