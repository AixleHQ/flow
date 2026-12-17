import { ActionIcon, Combobox, Textarea, Tooltip, useCombobox } from '@mantine/core';
import { IconArrowUp, IconPlayerStopFilled } from '@tabler/icons-react';
import { type FormEvent, type KeyboardEvent, useEffect, useMemo, useRef, useState } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { agentLabel } from 'shared/ui/sessions';

import { type ChatCommand, commandsFor, leadingCommand } from './chatModel';
import classes from './SessionChat.module.css';
import { useTabState } from './useTabState';

export interface ChatInputUrls {
  message: string;
  stop: string | null;
}

/**
 * Where the owner of a live session writes to its agent. The bridge sends the message as the
 * agent's next turn, or says why not; the reply then comes through the conversation itself.
 * A `/` at the start offers the commands the CLI listed; the CLI runs the one sent.
 */
export function ChatComposer({
  urls,
  agentType,
  working,
  commands = [],
  onSent,
  onStopped,
}: {
  urls: ChatInputUrls;
  agentType: string | null;
  working: boolean;
  commands?: ChatCommand[];
  onSent: (text: string) => void;
  onStopped: () => void;
}) {
  const [text, setText] = useTabState(`${urls.message}#draft`, '');
  const [busy, setBusy] = useState<'send' | 'stop' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const agent = agentLabel(agentType);
  const input = useRef<HTMLTextAreaElement>(null);
  const combobox = useCombobox({ onDropdownClose: () => combobox.resetSelectedOption() });
  const matches = useMemo(() => commandsFor(text, commands), [text, commands]);
  const menuOpen = combobox.dropdownOpened && matches.length > 0;
  const command = leadingCommand(text, commands);
  const described = command ? commands.find((c) => c.name === command.name) : null;

  // Enter takes the first command offered, as in the agent apps.
  useEffect(() => {
    if (menuOpen) combobox.selectFirstOption();
    // eslint-disable-next-line react-hooks/exhaustive-deps -- the store is a new object each render
  }, [menuOpen, matches]);

  const change = (value: string) => {
    setText(value);
    if (commandsFor(value, commands).length > 0) combobox.openDropdown();
    else combobox.closeDropdown();
  };

  const pick = (name: string) => change(`/${name} `);

  const post = async (kind: 'send' | 'stop', url: string, body: object | null, failed: string) => {
    setBusy(kind);
    setError(null);
    try {
      await apiRequest(url, {
        method: 'POST',
        headers: body ? { 'Content-Type': 'application/json' } : undefined,
        body: body ? JSON.stringify(body) : undefined,
      });
      return true;
    } catch (e) {
      setError(e instanceof ApiError ? e.message : failed);
      return false;
    } finally {
      setBusy(null);
    }
  };

  const send = async (event?: FormEvent) => {
    event?.preventDefault();
    const message = text.trim();
    if (!message || busy) return;
    if (await post('send', urls.message, { text: message }, 'The message was not sent. Try again.')) {
      setText('');
      onSent(message);
    }
  };

  const stop = async () => {
    if (!urls.stop || busy) return;
    if (await post('stop', urls.stop, null, `${agent} was not stopped. Try again.`)) onStopped();
  };

  // With the menu open, Enter and Tab take the command offered; the combobox handles Enter
  // after this, Tab here.
  const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.nativeEvent.isComposing) return;
    if (menuOpen && (event.key === 'Enter' || event.key === 'Tab')) {
      if (event.key === 'Tab') {
        event.preventDefault();
        combobox.clickSelectedOption();
      }
      return;
    }
    if (event.key !== 'Enter' || event.shiftKey) return;
    event.preventDefault();
    void send();
  };

  return (
    <form className={classes.composer} onSubmit={send}>
      <Combobox
        store={combobox}
        onOptionSubmit={(name) => {
          pick(name);
          input.current?.focus();
        }}
        position="top-start"
        offset={6}
        width="target"
        classNames={{ dropdown: classes.commandMenu, option: classes.commandOption }}
      >
        <Combobox.DropdownTarget>
          <div className={classes.composerBox}>
            <Combobox.EventsTarget>
              <Textarea
                ref={input}
                variant="unstyled"
                autosize
                minRows={1}
                maxRows={8}
                value={text}
                onChange={(e) => change(e.currentTarget.value)}
                onKeyDown={onKeyDown}
                onBlur={() => combobox.closeDropdown()}
                placeholder={commands.length > 0 ? `Message ${agent}, or / for commands` : `Message ${agent}`}
                aria-label={`Message to ${agent}`}
                className={classes.composerInput}
              />
            </Combobox.EventsTarget>
            <div className={classes.composerActions}>
              {working && urls.stop && (
                <Tooltip label={`Stop ${agent}`}>
                  <ActionIcon
                    variant="default"
                    radius="xl"
                    size={30}
                    onClick={() => void stop()}
                    loading={busy === 'stop'}
                    aria-label={`Stop ${agent}`}
                  >
                    <IconPlayerStopFilled size={12} />
                  </ActionIcon>
                </Tooltip>
              )}
              <ActionIcon
                type="submit"
                radius="xl"
                size={30}
                disabled={!text.trim() || busy === 'stop'}
                loading={busy === 'send'}
                aria-label="Send"
              >
                <IconArrowUp size={16} />
              </ActionIcon>
            </div>
          </div>
        </Combobox.DropdownTarget>
        <Combobox.Dropdown hidden={matches.length === 0} aria-label={`${agent} commands`}>
          <Combobox.Options mah={280} style={{ overflowY: 'auto' }}>
            {matches.map((c) => (
              <Combobox.Option key={c.name} value={c.name}>
                <span className={classes.commandName}>
                  /{c.name}
                  {c.hint && <span className={classes.commandHint}> {c.hint}</span>}
                </span>
                {c.description && <span className={classes.commandDescription}>{c.description}</span>}
              </Combobox.Option>
            ))}
          </Combobox.Options>
        </Combobox.Dropdown>
      </Combobox>
      {error ? (
        <p role="alert" className={classes.composerError}>
          {error}
        </p>
      ) : command ? (
        <p className={classes.composerHint}>
          <span className={classes.commandPill}>/{command.name}</span>{' '}
          {described?.description ?? `${agent} runs this command.`}
        </p>
      ) : (
        <p className={classes.composerHint}>Enter sends, Shift+Enter starts a new line.</p>
      )}
    </form>
  );
}
