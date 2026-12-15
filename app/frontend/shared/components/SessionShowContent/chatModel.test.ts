import { describe, expect, it } from 'vitest';

import { buildToolEntry } from 'test/factories/chatEntry';

import {
  buildTurns,
  type ChatEntry,
  diffStat,
  duration,
  exploreLabel,
  mergeChat,
  nextPollDelay,
  type ChatResponse,
  toolLabel,
  workSummary,
} from './chatModel';

describe('buildTurns', () => {
  it('splits turns at the person’s messages and folds consecutive reads into one step', () => {
    const entries: ChatEntry[] = [
      { id: 'u1', type: 'message', role: 'user', text: 'go', at: null },
      buildToolEntry({ id: 'r1', kind: 'read', name: 'Read', summary: '/a.md' }),
      buildToolEntry({ id: 's1', kind: 'search', name: 'Grep', summary: 'TODO' }),
      buildToolEntry({ id: 'c1', kind: 'command', name: 'Bash' }),
      { id: 'a1', type: 'message', role: 'agent', text: 'done', at: null },
      { id: 'n1', type: 'notice', text: 'Stopped by the person.', at: null },
      { id: 'u2', type: 'message', role: 'user', text: 'again', at: null },
    ];

    const turns = buildTurns(entries);

    expect(turns.map((t) => t.kind)).toEqual(['user', 'agent', 'notice', 'user']);
    const agent = turns[1] as Extract<(typeof turns)[number], { kind: 'agent' }>;
    expect(agent.blocks.map((b) => b.kind)).toEqual(['work', 'text']);
    const work = agent.blocks[0] as Extract<(typeof agent.blocks)[number], { kind: 'work' }>;
    expect(work.steps.map((s) => s.kind)).toEqual(['explore', 'tool']);
  });

  it('places a command sent from the chat by its time, and one later than the conversation at its end', () => {
    const entries: ChatEntry[] = [
      { id: 'u1', type: 'message', role: 'user', text: 'go', at: '2026-12-14T10:00:00Z' },
      { id: 'a1', type: 'message', role: 'agent', text: 'done', at: '2026-12-14T10:00:10Z' },
      { id: 'a2', type: 'message', role: 'agent', text: 'and this', at: null },
      { id: 'u2', type: 'message', role: 'user', text: 'again', at: '2026-12-14T10:01:00Z' },
    ];
    const commands = [
      { id: 'command-1', text: '/compact', at: '2026-12-14T10:02:00Z' },
      { id: 'command-0', text: '/model', at: '2026-12-14T10:00:30Z' },
    ];

    const turns = buildTurns(entries, commands);

    expect(turns.map((t) => (t.kind === 'command' ? t.command.text : t.kind))).toEqual([
      'user',
      'agent',
      '/model',
      'user',
      '/compact',
    ]);
    const agent = turns[1] as Extract<(typeof turns)[number], { kind: 'agent' }>;
    expect(agent.blocks).toHaveLength(2);
  });
});

describe('plans', () => {
  it('keeps one plan per turn, the latest, and joins the work it split', () => {
    const plan = (id: string, status: string): ChatEntry => ({
      id,
      type: 'plan',
      items: [{ text: 'Fix a.rb', status }],
      at: null,
    });
    const turns = buildTurns([
      plan('p1', 'in_progress'),
      buildToolEntry({ id: 'c1', kind: 'command', name: 'shell' }),
      plan('p2', 'in_progress'),
      buildToolEntry({ id: 'c2', kind: 'command', name: 'shell' }),
      plan('p3', 'completed'),
    ]);

    const agent = turns[0] as Extract<(typeof turns)[number], { kind: 'agent' }>;
    expect(agent.blocks.map((b) => b.kind)).toEqual(['work', 'plan']);
    expect(agent.blocks[1]).toMatchObject({ id: 'p3' });
    const work = agent.blocks[0] as Extract<(typeof agent.blocks)[number], { kind: 'work' }>;
    expect(work.steps.map((s) => s.id)).toEqual(['c1', 'c2']);
  });
});

describe('streamed chunks', () => {
  it('joins the pieces of one message that came in different reads, and nothing else', () => {
    const chunk = (id: string, role: 'user' | 'agent', text: string): ChatEntry => ({
      id,
      type: 'message',
      role,
      text,
      at: null,
      chunk: true,
    });
    const turns = buildTurns([
      chunk('1', 'user', 'Fix '),
      chunk('2', 'user', 'it'),
      chunk('3', 'agent', 'Do'),
      chunk('4', 'agent', 'ne.'),
      buildToolEntry({ id: 't', kind: 'command', name: 'shell' }),
      chunk('5', 'agent', 'Again.'),
    ]);

    expect(turns.map((t) => t.kind)).toEqual(['user', 'agent']);
    expect(turns[0]).toMatchObject({ entry: { text: 'Fix it' } });
    const agent = turns[1] as Extract<(typeof turns)[number], { kind: 'agent' }>;
    expect(agent.blocks.map((b) => (b.kind === 'text' ? b.entry.text : b.kind))).toEqual(['Done.', 'work', 'Again.']);
  });
});

describe('labels', () => {
  it('names a step the way someone watching would', () => {
    expect(toolLabel(buildToolEntry({ id: '1', kind: 'write', name: 'Edit', summary: '/w/app/x.rb' }))).toBe(
      'Edited x.rb',
    );
    expect(toolLabel(buildToolEntry({ id: '2', kind: 'write', name: 'Write', summary: '/w/new.md' }))).toBe(
      'Wrote new.md',
    );
    expect(
      toolLabel(buildToolEntry({ id: '3', kind: 'web', name: 'WebFetch', summary: 'https://docs.example.com/a' })),
    ).toBe('Opened docs.example.com');
    expect(toolLabel(buildToolEntry({ id: '4', kind: 'agent', name: 'Task', summary: 'Find the tests' }))).toBe(
      'Asked a helper to find the tests',
    );
    expect(toolLabel(buildToolEntry({ id: '5', kind: 'other', name: 'mcp__aixle-tools__finish_session' }))).toBe(
      'Used Flow: finish session',
    );
  });

  it('counts what a stretch of reading and work came to', () => {
    const reads = [
      buildToolEntry({ id: '1', kind: 'read', name: 'Read', summary: '/a' }),
      buildToolEntry({ id: '2', kind: 'read', name: 'Read', summary: '/a' }),
      buildToolEntry({ id: '3', kind: 'search', name: 'Grep', summary: 'x' }),
    ];
    expect(exploreLabel(reads)).toBe('Looked through 1 file and searched 1 time');
    expect(
      workSummary([
        { kind: 'explore', id: 'e', tools: reads },
        { kind: 'tool', id: 'c', tool: buildToolEntry({ id: 'c', kind: 'command', name: 'Bash' }) },
      ]),
    ).toBe('read 1 file, searched 1 time and ran 1 command');
  });

  it('measures a diff and a stretch of time', () => {
    expect(diffStat('-a\n-b\n+c')).toEqual({ added: 1, removed: 2 });
    expect(duration('2026-12-14T10:00:00Z', '2026-12-14T10:02:14Z')).toBe('2m 14s');
    expect(duration('2026-12-14T10:00:00Z', null)).toBeNull();
  });
});

describe('mergeChat', () => {
  const read = (o: Partial<ChatResponse>): ChatResponse => ({
    status: 'ok',
    live: true,
    entries: [],
    updates: [],
    cursor: 'c',
    reset: false,
    ...o,
  });
  const running = buildToolEntry({ id: 't1', kind: 'command', name: 'Bash', status: 'running' });

  it('adds what is new, replaces what was read again, and finishes earlier calls', () => {
    const first = mergeChat(null, read({ reset: true, entries: [running] }));
    const again = { id: 'u1', type: 'message' as const, role: 'user' as const, text: 'go', at: null };

    const next = mergeChat(
      first,
      read({ entries: [running, again], updates: [{ id: 't1', status: 'done', output: 'ok' }] }),
    );

    expect(next.entries.map((e) => e.id)).toEqual(['t1', 'u1']);
    expect(next.entries[0]).toMatchObject({ status: 'done', output: 'ok' });
  });

  it('keeps the same state when a read brought nothing, and starts over on a reset', () => {
    const first = mergeChat(null, read({ reset: true, entries: [running] }));

    expect(mergeChat(first, read({}))).toBe(first);
    expect(mergeChat(first, read({ reset: true, entries: [] })).entries).toEqual([]);
  });

  it('takes the commands of each read, and keeps them when a server sends none', () => {
    const command = { id: 'command-0', text: '/model', at: null };
    const first = mergeChat(null, read({ reset: true, entries: [running] }));

    const next = mergeChat(first, read({ commands: [command] }));

    expect(next).not.toBe(first);
    expect(next.commands).toEqual([command]);
    expect(mergeChat(next, read({})).commands).toEqual([command]);
  });

  it('polls quickly while things happen and backs off to 15 seconds', () => {
    expect(nextPollDelay(9000, true)).toBe(2000);
    expect(nextPollDelay(2000, false)).toBe(3000);
    expect(nextPollDelay(14000, false)).toBe(15000);
  });
});
