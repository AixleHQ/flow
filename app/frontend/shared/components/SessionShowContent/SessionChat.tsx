import { Loader, Spoiler, Text, UnstyledButton } from '@mantine/core';
import { IconArrowDown } from '@tabler/icons-react';
import { type ReactNode, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';

import { apiRequest } from 'shared/lib/apiFetch';
import { MarkdownPreview } from 'shared/resources/assets/MarkdownPreview';
import { agentLabel, AgentLogo } from 'shared/ui/sessions';

import { ChatComposer, type ChatInputUrls } from './ChatComposer';
import {
  type AgentTurn,
  buildTurns,
  type ChatCommand,
  type ChatResponse,
  type ChatState,
  leadingCommand,
  mergeChat,
  nextPollDelay,
  shortTime,
} from './chatModel';
import { PlanCard, WorkBlock, WorkingRow } from './ChatSteps';
import classes from './SessionChat.module.css';
import { useTabState } from './useTabState';

function UserTurn({
  text,
  at,
  agent,
  commands,
  sending = false,
}: {
  text: string;
  at: string | null;
  agent: string;
  commands: ChatCommand[];
  sending?: boolean;
}) {
  const command = leadingCommand(text, commands);
  return (
    <article
      className={sending ? `${classes.user} ${classes.sending}` : classes.user}
      aria-label={sending ? `Message on its way to ${agent}` : `Message to ${agent}`}
      title={shortTime(at) ?? undefined}
    >
      <Spoiler maxHeight={132} showLabel="Show all" hideLabel="Show less" classNames={{ control: classes.more }}>
        <div className={classes.userText}>
          {command ? (
            <>
              <span className={classes.commandPill}>/{command.name}</span>
              {command.rest}
            </>
          ) : (
            text
          )}
        </div>
      </Spoiler>
    </article>
  );
}

function AgentReply({
  turn,
  agentType,
  live,
  last,
}: {
  turn: AgentTurn;
  agentType: string | null;
  live: boolean;
  last: boolean;
}) {
  const time = shortTime(turn.at);
  return (
    <article className={classes.agentTurn} aria-label={`${agentLabel(agentType)} replied`}>
      <header className={classes.agentHead}>
        <AgentLogo agentType={agentType} size={20} />
        <span className={classes.agentName}>{agentLabel(agentType)}</span>
        {time && <time className={classes.time}>{time}</time>}
      </header>
      <div className={classes.agentBody}>
        {turn.blocks.map((block, i) => {
          if (block.kind === 'text') {
            return (
              <div key={block.id} className={classes.reply}>
                <MarkdownPreview source={block.entry.text} />
              </div>
            );
          }
          if (block.kind === 'plan') return <PlanCard key={block.id} entry={block.entry} />;
          return <WorkBlock key={block.id} block={block} active={live && last && i === turn.blocks.length - 1} />;
        })}
      </div>
    </article>
  );
}

const SENT_SHOWN_FOR = 45_000;
const NO_COMMANDS: ChatCommand[] = [];

/** The agent has the turn but has written nothing of it yet. */
function AgentWorking({ agentType }: { agentType: string | null }) {
  return (
    <div className={classes.agentTurn}>
      <header className={classes.agentHead}>
        <AgentLogo agentType={agentType} size={20} />
        <span className={classes.agentName}>{agentLabel(agentType)}</span>
      </header>
      <div className={classes.work}>
        <ul className={classes.steps}>
          <WorkingRow />
        </ul>
      </div>
    </div>
  );
}

/**
 * A chat session's conversation, the way the agent apps show one: what its bridge recorded,
 * polled while the session runs. With `input`, its owner writes to the agent
 * from it too. `fill` takes the height of a bounded parent; without it the view has a
 * height of its own.
 */
export function SessionChat({
  url,
  live,
  agentType,
  input = null,
  fill = false,
}: {
  url: string;
  live: boolean;
  agentType: string | null;
  input?: ChatInputUrls | null;
  fill?: boolean;
}) {
  const [data, setData] = useState<ChatState | null>(null);
  const [failed, setFailed] = useState(false);
  const [behind, setBehind] = useState(false);
  // A message sent to the agent, shown until the transcript has it.
  const [sent, setSent] = useTabState<{ text: string; after: number; until: number } | null>(`${url}#sent`, null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const atBottom = useRef(true);
  const readNow = useRef<() => void>(() => {});
  const agent = agentLabel(agentType);

  // Each read sends back the cursor of the one before, so the server reads and sends only
  // what the agent added since. A hidden tab does not poll at all.
  useEffect(() => {
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let cursor: string | null = null;
    let delay = nextPollDelay(0, true);
    let reading = false;
    let readAgain = false;
    let polling = live;

    const onVisible = () => {
      if (document.hidden) return;
      document.removeEventListener('visibilitychange', onVisible);
      void load();
    };
    const schedule = () => {
      if (cancelled) return;
      if (document.hidden) {
        document.addEventListener('visibilitychange', onVisible);
      } else {
        timer = setTimeout(load, delay);
      }
    };
    async function load() {
      if (cancelled) return;
      if (reading) {
        readAgain = true;
        return;
      }
      reading = true;
      clearTimeout(timer);
      try {
        const query = cursor ? `?cursor=${encodeURIComponent(cursor)}` : '';
        const next = await apiRequest<ChatResponse>(`${url}${query}`);
        if (cancelled) return;
        cursor = next.cursor;
        polling = next.live;
        delay = nextPollDelay(delay, next.reset || next.entries.length > 0 || next.updates.length > 0);
        setData((prev) => mergeChat(prev, next));
        setFailed(false);
        if (polling) schedule();
      } catch {
        if (cancelled) return;
        setFailed(true);
        delay = nextPollDelay(delay, false);
        if (polling) schedule();
      } finally {
        reading = false;
        if (readAgain) {
          readAgain = false;
          void load();
        }
      }
    }
    readNow.current = () => {
      delay = nextPollDelay(delay, true);
      void load();
    };
    void load();
    return () => {
      cancelled = true;
      readNow.current = () => {};
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [url, live]);

  const turns = useMemo(() => buildTurns(data?.entries ?? []), [data]);
  const commands = data?.commands ?? NO_COMMANDS;
  const isLive = !!data?.live;
  const said = turns.filter((turn) => turn.kind === 'user').length;
  const waiting = sent !== null && said <= sent.after;
  const lastTurn = turns.at(-1);
  const awaitingAgent = waiting || lastTurn?.kind === 'user';
  const working = isLive && (awaitingAgent || (lastTurn?.kind === 'agent' && lastTurn.blocks.at(-1)?.kind === 'work'));

  const onSent = (text: string) => {
    atBottom.current = true;
    setSent({ text, after: said, until: Date.now() + SENT_SHOWN_FOR });
    readNow.current();
  };

  // A CLI may never write the message down: Gemini takes a stopped turn out of its
  // history, the person's message with it.
  useEffect(() => {
    if (!sent) return;
    const timer = setTimeout(() => setSent(null), sent.until - Date.now());
    return () => clearTimeout(timer);
  }, [sent, setSent]);

  useLayoutEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    if (atBottom.current) el.scrollTop = el.scrollHeight;
    else setBehind(true);
  }, [turns, waiting]);

  const onScroll = () => {
    const el = scrollRef.current;
    if (!el) return;
    atBottom.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80;
    if (atBottom.current) setBehind(false);
  };

  const jumpToLatest = () => {
    const el = scrollRef.current;
    if (el) el.scrollTo({ top: el.scrollHeight, behavior: 'smooth' });
  };

  let body: ReactNode;
  if (!data) {
    body = failed ? (
      <Text size="sm" c="var(--app-text-secondary)" ta="center" py="xl">
        {live
          ? 'The conversation did not load. It is tried again while the session runs.'
          : 'The conversation did not load. Reload the page to try again.'}
      </Text>
    ) : (
      <Loader size="sm" mx="auto" my="xl" aria-label="Loading the conversation" />
    );
  } else if (turns.length === 0 && !waiting) {
    body = isLive ? (
      <Text size="sm" c="var(--app-text-secondary)" ta="center" py="xl">
        {input ? 'Nothing said yet. Write to the agent below.' : 'Nothing said yet.'}
      </Text>
    ) : (
      <Text size="sm" c="var(--app-text-secondary)" ta="center" py="xl">
        This session recorded no conversation.
      </Text>
    );
  } else {
    body = (
      <>
        {turns.map((turn, i) => {
          if (turn.kind === 'user') {
            return (
              <UserTurn key={turn.id} text={turn.entry.text} at={turn.entry.at} agent={agent} commands={commands} />
            );
          }
          if (turn.kind === 'notice') {
            return (
              <p key={turn.id} className={classes.notice}>
                {turn.entry.text}
              </p>
            );
          }
          return (
            <AgentReply key={turn.id} turn={turn} agentType={agentType} live={isLive} last={i === turns.length - 1} />
          );
        })}
        {waiting && sent && <UserTurn text={sent.text} at={null} agent={agent} commands={commands} sending />}
        {isLive && awaitingAgent && <AgentWorking agentType={agentType} />}
      </>
    );
  }

  return (
    <div className={fill ? classes.root : `${classes.root} ${classes.fixed}`}>
      <div className={classes.stage}>
        <div ref={scrollRef} className={classes.scroller} onScroll={onScroll} role="log" aria-label="Conversation">
          <div className={classes.column}>{body}</div>
        </div>
        {behind && (
          <UnstyledButton className={classes.jump} onClick={jumpToLatest}>
            <IconArrowDown size={14} aria-hidden />
            Latest
          </UnstyledButton>
        )}
      </div>
      {failed && data && (
        <p role="status" className={classes.stale}>
          The conversation is not updating. Trying again…
        </p>
      )}
      {input && isLive && (
        <ChatComposer
          urls={input}
          agentType={agentType}
          working={working}
          commands={commands}
          onSent={onSent}
          onStopped={() => setSent(null)}
        />
      )}
    </div>
  );
}
