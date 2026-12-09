import { describe, expect, it } from 'vitest';

import { findHardWrappedLink } from './hardWrappedLink';

function buffer(rows: string[]) {
  return [(line: number) => rows[line - 1] ?? '', rows.length] as const;
}

describe('findHardWrappedLink', () => {
  const rows = [
    'Browser did not open? Use the url below to sign in:',
    '',
    'https://claude.ai/oauth/authorize?code=true&client_id=9d1c',
    '250a-e61b-44d9-88ed-5944d1962f5e&state=abc',
    '',
    'Paste code here if prompted >',
  ];

  it('rejoins a URL the CLI hard-wrapped across rows, from any of its rows', () => {
    const expected = {
      url: 'https://claude.ai/oauth/authorize?code=true&client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e&state=abc',
      start: { x: 1, y: 3 },
      end: { x: 42, y: 4 },
    };

    expect(findHardWrappedLink(3, ...buffer(rows))).toEqual(expected);
    expect(findHardWrappedLink(4, ...buffer(rows))).toEqual(expected);
  });

  it('starts the link after prose on its first row', () => {
    const cursor = ['Open a browser and navigate to this link: https://cursor.com/login?c=ab', 'cd12&x=1', ''];

    expect(findHardWrappedLink(2, ...buffer(cursor))).toEqual({
      url: 'https://cursor.com/login?c=abcd12&x=1',
      start: { x: 43, y: 1 },
      end: { x: 8, y: 2 },
    });
  });

  it('finds nothing on rows without a URL', () => {
    expect(findHardWrappedLink(1, ...buffer(rows))).toBeNull();
    expect(findHardWrappedLink(6, ...buffer(rows))).toBeNull();
    expect(findHardWrappedLink(1, ...buffer(['standalone']))).toBeNull();
  });

  it('does not claim a bare word above a URL as part of the link', () => {
    const lines = ['done', 'https://example.com/a'];

    expect(findHardWrappedLink(1, ...buffer(lines))).toBeNull();
    expect(findHardWrappedLink(2, ...buffer(lines))?.url).toBe('https://example.com/a');
  });

  // Antigravity CLI (agy 1.5.13) prints its OAuth URL block with a one-space
  // left indent AND — because the URL chunk is one character short of the pane
  // width — one trailing space on every wrapped row. Row layout captured live
  // from `term.buffer.active.getLine(i).translateToString(true)` on an 86-col
  // pane, reflecting exactly what xterm's link provider sees.
  it('rejoins an indented hard-wrapped URL with trailing padding on every row', () => {
    const antigravity = [
      ' Your browser should open automatically. If not:',
      '',
      ' https://accounts.google.com/o/oauth2/auth?access_type=offline&client_id=107100606059 ',
      ' 1-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com&code_challenge=uArmjrK ',
      ' 03XjXdtTdhY2hhs3xbsxWDzlkibX_q1JJ9xs&code_challenge_method=S256&prompt=consent&redir ',
      ' ect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback&response_type=code&scope=h ',
      ' ttps%3A%2F%2Fwww.googleapis.com%2Fauth%2Fcloud-platform+https%3A%2F%2Fwww.googleapis ',
      ' .com%2Fauth%2Fuserinfo.email+https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fuserinfo.prof ',
      ' ile+https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fcclog+https%3A%2F%2Fwww.googleapis.com ',
      ' %2Fauth%2Fexperimentsandconfigs+https%3A%2F%2Fwww.googleapis.com%2Fauth%2Faicode+ope ',
      ' nid&state=G2x400gTTxEmynzycu9ipQ',
    ];
    const expectedUrl = antigravity
      .slice(2)
      .map((r) => r.trim())
      .join('');

    for (let line = 3; line <= antigravity.length; line += 1) {
      const result = findHardWrappedLink(line, ...buffer(antigravity));
      expect(result?.url, `line ${line}`).toBe(expectedUrl);
      // Column 2 of row 3 is where the `h` lands after the one-space indent.
      expect(result?.start, `line ${line} start`).toEqual({ x: 2, y: 3 });
    }
  });
});
