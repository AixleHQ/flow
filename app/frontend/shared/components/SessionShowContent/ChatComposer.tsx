import { ActionIcon, Textarea, Tooltip } from '@mantine/core';
import { IconArrowUp, IconPlayerStopFilled } from '@tabler/icons-react';
import { type FormEvent, type KeyboardEvent, useState } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { agentLabel } from 'shared/ui/sessions';

import classes from './SessionChat.module.css';
import { useTabState } from './useTabState';

export interface ChatInputUrls {
  message: string;
  stop: string | null;
}

/**
 * Where the owner of a live session writes to its agent. The server types the message
 * into the agent's terminal only while the agent waits at its prompt, and says why not
 * otherwise; the reply then comes through the conversation itself.
 */
export function ChatComposer({
  urls,
  agentType,
  working,
  onSent,
  onStopped,
}: {
  urls: ChatInputUrls;
  agentType: string | null;
  working: boolean;
  onSent: (text: string) => void;
  onStopped: () => void;
}) {
  const [text, setText] = useTabState(`${urls.message}#draft`, '');
  const [busy, setBusy] = useState<'send' | 'stop' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const agent = agentLabel(agentType);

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

  const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key !== 'Enter' || event.shiftKey || event.nativeEvent.isComposing) return;
    event.preventDefault();
    void send();
  };

  return (
    <form className={classes.composer} onSubmit={send}>
      <div className={classes.composerBox}>
        <Textarea
          variant="unstyled"
          autosize
          minRows={1}
          maxRows={8}
          value={text}
          onChange={(e) => setText(e.currentTarget.value)}
          onKeyDown={onKeyDown}
          placeholder={`Message ${agent}`}
          aria-label={`Message to ${agent}`}
          className={classes.composerInput}
        />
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
      {error ? (
        <p role="alert" className={classes.composerError}>
          {error}
        </p>
      ) : (
        <p className={classes.composerHint}>Enter sends, Shift+Enter starts a new line.</p>
      )}
    </form>
  );
}
