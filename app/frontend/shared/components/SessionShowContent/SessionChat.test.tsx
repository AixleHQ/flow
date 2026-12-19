import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildToolEntry } from 'test/factories/chatEntry';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderPage, screen, userEvent, within } from 'test/renderPage';

import type { ChatEntry, ChatResponse } from './chatModel';
import { SessionChat } from './SessionChat';

const URL = '/api/v1/terminal_sessions/7/chat';

const entries: ChatEntry[] = [
  {
    id: 'u1',
    type: 'message',
    role: 'user',
    text: 'Collect the tasks from the meeting notes',
    at: '2026-12-14T10:00:00Z',
  },
  buildToolEntry({
    id: 't1',
    kind: 'read',
    name: 'Read',
    summary: '/workspace/notes/monday.md',
    at: '2026-12-14T10:00:05Z',
  }),
  buildToolEntry({
    id: 't2',
    kind: 'command',
    name: 'Bash',
    summary: 'Count the notes',
    detail: 'ls notes | wc -l',
    output: '3',
  }),
  buildToolEntry({
    id: 't3',
    kind: 'command',
    name: 'Bash',
    summary: 'Check the dates',
    detail: 'grep -c date notes/*',
    status: 'failed',
  }),
  buildToolEntry({
    id: 't4',
    kind: 'write',
    name: 'Edit',
    summary: '/workspace/tasks.md',
    diff: '-old task\n+new task',
  }),
  { id: 'a1', type: 'message', role: 'agent', text: 'Found **three** tasks.', at: '2026-12-14T10:02:14Z' },
];

const read = (body: Partial<ChatResponse>): ChatResponse => ({
  status: 'ok',
  live: false,
  entries: [],
  updates: [],
  commands: null,
  cursor: null,
  reset: true,
  ...body,
});

const answer = (body: Partial<ChatResponse>) => answerFetch({ [`GET ${URL}`]: read(body) });

/** Each read of the conversation answers with the next body; the last one repeats. */
const answerReads = (...bodies: (ChatResponse | (() => Response))[]) => {
  let n = 0;
  return answerFetch({
    [`GET ${URL}`]: () => {
      const body = bodies[Math.min(n++, bodies.length - 1)];
      return typeof body === 'function' ? body() : body;
    },
  });
};

beforeEach(() => sessionStorage.clear());

describe('SessionChat', () => {
  it('reads like a chat: the request, the work folded under what it came to, the answer', async () => {
    answer({ entries });

    renderPage(<SessionChat url={URL} agentType="claude_code" live={false} />);

    expect(await screen.findByText('Collect the tasks from the meeting notes')).toBeInTheDocument();
    const reply = screen.getByRole('article', { name: 'Claude Code replied' });
    expect(within(reply).getByText('three')).toBeInTheDocument();
    const work = within(reply).getByRole('button', { name: /Worked for 2m 9s/ });
    expect(work).toHaveAttribute('aria-expanded', 'false');
    expect(work).toHaveTextContent('read 1 file, ran 2 commands and changed 1 file, 1 did not work');
  });

  it('opens a change to its diff and a command to what it printed', async () => {
    answer({ entries });
    renderPage(<SessionChat url={URL} agentType="claude_code" live={false} />);

    await userEvent.click(await screen.findByRole('button', { name: /Worked for/ }));
    const edit = await screen.findByRole('button', { name: /Edited tasks\.md/ });
    expect(edit).toHaveTextContent('+1−1');
    await userEvent.click(edit);
    expect(await screen.findByText('new task')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /Count the notes/ }));
    expect(await screen.findByText('ls notes | wc -l')).toBeInTheDocument();
  });

  it('keeps the work in progress open and shows the agent at work', async () => {
    answer({
      live: true,
      entries: [
        entries[0],
        buildToolEntry({ id: 't9', kind: 'command', name: 'Bash', summary: 'Run the tests', status: 'running' }),
      ],
    });

    renderPage(<SessionChat url={URL} agentType="claude_code" live />);

    expect(await screen.findByText('Run the tests')).toBeInTheDocument();
    expect(screen.getByRole('img', { name: 'Running' })).toBeInTheDocument();
  });

  it('shows the agent working when the last word is the person’s', async () => {
    answer({ live: true, entries: [entries[0]] });

    renderPage(<SessionChat url={URL} agentType="claude_code" live />);

    expect(await screen.findByText('Working')).toBeInTheDocument();
  });

  describe('following a live session', () => {
    const nextRead = () => act(() => vi.advanceTimersByTimeAsync(2000));

    beforeEach(() => {
      vi.useFakeTimers({ shouldAdvanceTime: true });
    });

    afterEach(() => {
      vi.useRealTimers();
    });

    it('asks each time only for what the agent added since the last read', async () => {
      const fetchSpy = answerReads(
        read({ live: true, entries: [entries[0]], cursor: 'c1' }),
        read({ live: true, entries: [entries[5]], cursor: 'c2', reset: false }),
      );
      renderPage(<SessionChat url={URL} agentType="claude_code" live />);
      await screen.findByText('Collect the tasks from the meeting notes');

      await nextRead();

      expect(await screen.findByText('three')).toBeInTheDocument();
      expect(screen.getByText('Collect the tasks from the meeting notes')).toBeInTheDocument();
      expect(fetchSpy.mock.calls.map(([url]) => String(url))).toEqual([URL, `${URL}?cursor=c1`]);
    });

    it('folds the work it watched under what it came to once the agent answers', async () => {
      answerReads(
        read({ live: true, entries: entries.slice(0, 5), cursor: 'c1' }),
        read({ live: true, entries: [entries[5]], cursor: 'c2', reset: false }),
      );
      renderPage(<SessionChat url={URL} agentType="claude_code" live />);
      await screen.findByText('Count the notes');
      expect(screen.queryByRole('button', { name: /Worked for/ })).not.toBeInTheDocument();

      await nextRead();

      expect(await screen.findByRole('button', { name: /Worked for/ })).toHaveAttribute('aria-expanded', 'false');
    });

    it('says so when the conversation stops updating', async () => {
      answerReads(read({ live: true, entries: [entries[0]], cursor: 'c1' }), () => jsonResponse({}, 500));
      renderPage(<SessionChat url={URL} agentType="claude_code" live />);
      await screen.findByText('Collect the tasks from the meeting notes');

      await nextRead();

      expect(await screen.findByRole('status')).toHaveTextContent('The conversation is not updating');
      expect(screen.getByText('Collect the tasks from the meeting notes')).toBeInTheDocument();
    });
  });

  describe('writing to the agent', () => {
    const MESSAGE = '/api/v1/terminal_sessions/7/chat_message';
    const STOP = '/api/v1/terminal_sessions/7/chat_stop';
    const running = buildToolEntry({
      id: 't9',
      kind: 'command',
      name: 'Bash',
      summary: 'Run the tests',
      status: 'running',
    });
    const live = (extra: ChatEntry[], post: Record<string, unknown> = {}) =>
      answerFetch({ [`GET ${URL}`]: read({ live: true, entries: extra }), ...post });

    it('sends what the owner writes, and shows it on its way until the transcript has it', async () => {
      let sent: unknown = null;
      live([entries[0], entries[5]], {
        [`POST ${MESSAGE}`]: (init?: RequestInit) => {
          sent = JSON.parse(String(init?.body));
          return new Response(null, { status: 204 });
        },
      });
      renderPage(<SessionChat url={URL} agentType="claude_code" live input={{ message: MESSAGE, stop: STOP }} />);

      const box = await screen.findByRole('textbox', { name: 'Message to Claude Code' });
      await userEvent.type(box, 'Add a summary line{Enter}');

      expect(await screen.findByRole('article', { name: 'Message on its way to Claude Code' })).toHaveTextContent(
        'Add a summary line',
      );
      expect(sent).toEqual({ text: 'Add a summary line' });
      expect(box).toHaveValue('');
      expect(screen.getByText('Working')).toBeInTheDocument();
    });

    describe('the CLI’s commands', () => {
      const commands = [
        { name: 'review', description: 'Review the uncommitted changes', hint: 'instructions' },
        { name: 'compact', description: 'Summarize the conversation', hint: null },
      ];

      it('offers them after a slash, takes the one picked, and sends it with what follows', async () => {
        let sent: unknown = null;
        answerFetch({
          [`GET ${URL}`]: read({ live: true, entries: [entries[0], entries[5]], commands }),
          [`POST ${MESSAGE}`]: (init?: RequestInit) => {
            sent = JSON.parse(String(init?.body));
            return new Response(null, { status: 204 });
          },
        });
        renderPage(<SessionChat url={URL} agentType="codex" live input={{ message: MESSAGE, stop: STOP }} />);

        const box = await screen.findByRole('textbox', { name: 'Message to Codex' });
        expect(box).toHaveAttribute('placeholder', 'Message Codex, or / for commands');
        await userEvent.type(box, '/rev');

        expect(await screen.findByRole('option', { name: /^\/review/ })).toHaveTextContent(
          '/review instructionsReview the uncommitted changes',
        );
        expect(screen.queryByRole('option', { name: /compact/ })).not.toBeInTheDocument();

        await userEvent.keyboard('{Enter}');

        expect(box).toHaveValue('/review ');
        expect(sent).toBeNull();
        expect(screen.getByText('Review the uncommitted changes')).toBeInTheDocument();

        await userEvent.type(box, 'the last commit{Enter}');

        expect(sent).toEqual({ text: '/review the last commit' });
        const message = await screen.findByRole('article', { name: 'Message on its way to Codex' });
        expect(within(message).getByText('/review')).toBeInTheDocument();
      });

      it('moves through them with the arrows, takes one with Tab, and closes on Escape', async () => {
        answerFetch({ [`GET ${URL}`]: read({ live: true, entries: [entries[0], entries[5]], commands }) });
        renderPage(<SessionChat url={URL} agentType="codex" live input={{ message: MESSAGE, stop: STOP }} />);

        const box = await screen.findByRole('textbox', { name: 'Message to Codex' });
        await userEvent.type(box, '/');
        await screen.findByRole('option', { name: /compact/ });
        await userEvent.keyboard('{ArrowDown}{Tab}');

        expect(box).toHaveValue('/compact ');

        await userEvent.clear(box);
        await userEvent.type(box, '/co');
        await screen.findByRole('option', { name: /compact/ });
        await userEvent.keyboard('{Escape}');

        expect(screen.queryByRole('option', { name: /compact/ })).not.toBeInTheDocument();
        expect(box).toHaveValue('/co');
      });
    });

    it('starts a new line on Shift+Enter instead of sending', async () => {
      live([entries[0], entries[5]]);
      renderPage(<SessionChat url={URL} agentType="claude_code" live input={{ message: MESSAGE, stop: null }} />);

      const box = await screen.findByRole('textbox', { name: 'Message to Claude Code' });
      await userEvent.type(box, 'First{Shift>}{Enter}{/Shift}second');

      expect(box).toHaveValue('First\nsecond');
    });

    it('keeps an unsent message when the chat is shown again', async () => {
      live([entries[0], entries[5]]);
      const input = { message: MESSAGE, stop: STOP };
      const { unmount } = renderPage(<SessionChat url={URL} agentType="claude_code" live input={input} />);
      await userEvent.type(await screen.findByRole('textbox', { name: 'Message to Claude Code' }), 'Half a thought');
      unmount();

      renderPage(<SessionChat url={URL} agentType="claude_code" live input={input} />);

      expect(await screen.findByRole('textbox', { name: 'Message to Claude Code' })).toHaveValue('Half a thought');
    });

    it('keeps the message and says why when the agent could not take it', async () => {
      live([entries[0], entries[5]], {
        [`POST ${MESSAGE}`]: jsonResponse(
          { code: 'chat_busy', message: 'The agent is still working. Wait for its answer, or stop it.' },
          409,
        ),
      });
      renderPage(<SessionChat url={URL} agentType="claude_code" live input={{ message: MESSAGE, stop: STOP }} />);

      const box = await screen.findByRole('textbox', { name: 'Message to Claude Code' });
      await userEvent.type(box, 'Add a summary line{Enter}');

      expect(await screen.findByRole('alert')).toHaveTextContent('The agent is still working');
      expect(box).toHaveValue('Add a summary line');
    });

    it('offers Stop while the agent works, for a CLI that can be stopped', async () => {
      let stopped = false;
      live([entries[0], running], {
        [`POST ${STOP}`]: () => {
          stopped = true;
          return new Response(null, { status: 204 });
        },
      });
      renderPage(<SessionChat url={URL} agentType="claude_code" live input={{ message: MESSAGE, stop: STOP }} />);

      await userEvent.click(await screen.findByRole('button', { name: 'Stop Claude Code' }));

      expect(stopped).toBe(true);
    });

    it('has no Stop for a CLI whose interrupt is not known', async () => {
      live([entries[0], running]);
      renderPage(<SessionChat url={URL} agentType="grok" live input={{ message: MESSAGE, stop: null }} />);

      await screen.findByText('Run the tests');
      expect(screen.queryByRole('button', { name: /^Stop/ })).not.toBeInTheDocument();
    });

    it('has no Stop once the agent has answered', async () => {
      live([entries[0], entries[5]]);
      renderPage(<SessionChat url={URL} agentType="claude_code" live input={{ message: MESSAGE, stop: STOP }} />);

      await screen.findByRole('textbox', { name: 'Message to Claude Code' });
      expect(screen.queryByRole('button', { name: 'Stop Claude Code' })).not.toBeInTheDocument();
    });

    it('is not offered on a finished session', async () => {
      answer({ entries });
      renderPage(
        <SessionChat url={URL} agentType="claude_code" live={false} input={{ message: MESSAGE, stop: STOP }} />,
      );

      await screen.findByText('Collect the tasks from the meeting notes');
      expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
    });
  });

  it('does not show the agent working before anyone has asked it anything', async () => {
    answer({ live: true });

    renderPage(
      <SessionChat url={URL} agentType="claude_code" live input={{ message: `${URL}/message`, stop: null }} />,
    );

    expect(await screen.findByText('Nothing said yet. Write to the agent below.')).toBeInTheDocument();
    expect(screen.queryByText('Working')).not.toBeInTheDocument();
  });

  it('asks for a reload when a finished session’s conversation does not load', async () => {
    answerReads(() => jsonResponse({}, 500));

    renderPage(<SessionChat url={URL} agentType="claude_code" live={false} />);

    expect(await screen.findByText(/Reload the page to try again/)).toBeInTheDocument();
  });

  it('says so when a finished session recorded nothing', async () => {
    answer({ status: 'unavailable' });

    renderPage(<SessionChat url={URL} agentType="claude_code" live={false} />);

    expect(await screen.findByText(/This session recorded no conversation/)).toBeInTheDocument();
  });
});
