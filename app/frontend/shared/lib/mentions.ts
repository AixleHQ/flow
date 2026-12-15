// @mentions in task comments (docs/design/task-comment-mentions.md). A mention is stored in the
// body as `@[Ana Ruiz](user:12)` or `@[Design](team:3)`. The server parses the same grammar
// (TaskComments::Mentions::PATTERN): change one side only together with the other.

export type MentionKind = 'user' | 'team';

const MENTION_SOURCE = String.raw`@\[([^\[\]\n]{1,100})\]\((user|team):([1-9]\d{0,17})\)`;
const MENTION_HREF = /^(user|team):([1-9]\d{0,17})$/;

export function mentionToken(kind: MentionKind, id: number, name: string): string {
  const label =
    name
      .replace(/[[\]\n]/g, ' ')
      .trim()
      .slice(0, 100) || 'someone';
  return `@[${label}](${kind}:${id})`;
}

export interface ScannedMention {
  from: number;
  to: number;
  kind: MentionKind;
  id: number;
  label: string;
}

/** Every mention token in `text`, with where it sits. */
export function scanMentions(text: string): ScannedMention[] {
  return Array.from(text.matchAll(new RegExp(MENTION_SOURCE, 'g')), (match) => ({
    from: match.index,
    to: match.index + match[0].length,
    kind: match[2] as MentionKind,
    id: Number(match[3]),
    label: match[1],
  }));
}

/** The body with each mention as a markdown link `[Name](user:12)`, for MentionLink to draw. */
export function mentionsAsLinks(body: string): string {
  return body.replace(new RegExp(MENTION_SOURCE, 'g'), '[$1]($2:$3)');
}

export function parseMentionHref(href: string | undefined): { kind: MentionKind; id: number } | null {
  const match = href ? MENTION_HREF.exec(href) : null;
  return match ? { kind: match[1] as MentionKind, id: Number(match[2]) } : null;
}

/** react-markdown drops links whose scheme it does not know; a mention's `user:` / `team:` stays. */
export function keepMentionHrefs(fallback: (url: string) => string): (url: string) => string {
  return (url) => (MENTION_HREF.test(url) ? url : fallback(url));
}

// What is being typed after an `@`: a name's first word, and maybe the start of its second.
const QUERY_BEFORE_CARET = /(?:^|[\s(])@([\p{L}\p{N}._'-]{0,30}(?: [\p{L}\p{N}._'-]{0,30})?)$/u;

/** The `@query` that ends at `caret`, or null when the caret is not in one. */
export function mentionQueryAt(text: string, caret: number): { query: string; from: number } | null {
  const match = QUERY_BEFORE_CARET.exec(text.slice(0, caret));
  if (!match) return null;
  return { query: match[1], from: caret - match[1].length - 1 };
}

/** Whether `name` matches a typed query: every word of the query starts a word of the name. */
export function nameMatches(name: string, query: string): boolean {
  const words = name.toLowerCase().split(/\s+/);
  return query
    .toLowerCase()
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .every((part) => words.some((word) => word.startsWith(part)));
}

/** Where in `name` each word of `query` matched, as flat [from, to, from, to, …] pairs. */
export function nameMatchRanges(name: string, query: string): number[] {
  const lower = name.toLowerCase();
  const starts = Array.from(lower.matchAll(/\S+/g), (word) => word.index);
  const pairs: [number, number][] = [];
  for (const part of query.toLowerCase().trim().split(/\s+/).filter(Boolean)) {
    const at = starts.find((start) => lower.startsWith(part, start));
    if (at !== undefined) pairs.push([at, at + part.length]);
  }
  return pairs.sort((a, b) => a[0] - b[0]).flat();
}
