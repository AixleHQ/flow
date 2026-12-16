#!/usr/bin/env node
// The chat interface of a session: drives the agent CLI over a protocol instead of its TUI,
// and runs in the session's tmux pane in the TUI's place (Sessions::Chat::Bridge).
//
//   node bridge.mjs --dialect acp|claude|codex [--model M] [--effort E] [--mode M]
//                   [--prompt-file F] [--resume ID] [--dir D] -- <agent command…>
//
// Dialects:
//   acp     the Agent Client Protocol, which Gemini, Antigravity, Cursor, Kiro, Copilot,
//           Grok and OpenCode speak natively (`<cli> acp`, `--acp`, `agent stdio`).
//   claude  Claude Code's own `-p --input-format stream-json --output-format stream-json`.
//   codex   `codex app-server`, OpenAI's JSON-RPC protocol for clients of Codex.
//
// Whatever the dialect, what the agent does is written to <dir>/events.jsonl as ACP
// `session/update` objects, one `{"at", "update"}` per line, with four kinds of the bridge's
// own: `turn_end`, `notice`, `usage` and `session_started`. Sessions::Chat::BridgeTranscript
// reads that file. <dir>/state.json says whether the agent is starting, at rest or working,
// and <dir>/session-id holds the CLI's own id of the conversation, for a restore.
//
// The pane is the bridge's input: what is typed there and submitted with Enter is a message
// to the agent, a bracketed paste is one message whatever its lines, and Escape or Ctrl-C
// stops the running turn. Everything Flow sends a session (the chat, a page's messages, the
// reminders, a renewed sign-in) is typed into the pane (Sessions::PaneInput), so it reaches
// the agent this way too. A message that arrives while a turn runs waits for its end.
//
// Every permission the agent asks for is granted: the container is the sandbox, as it is for
// the TUIs, which run with their skip-permissions flags.

import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';

const VERSION = '1';
const MAX_TEXT = 16_000;

// ---------------------------------------------------------------------------------------------
// Arguments

function parseArgs(argv) {
  const opts = { command: [] };
  const split = argv.indexOf('--');
  const own = split === -1 ? argv : argv.slice(0, split);
  opts.command = split === -1 ? [] : argv.slice(split + 1);
  for (let i = 0; i < own.length; i += 1) {
    const key = own[i].replace(/^--/, '').replace(/-([a-z])/g, (_, c) => c.toUpperCase());
    opts[key] = own[i + 1];
    i += 1;
  }
  return opts;
}

const opts = parseArgs(process.argv.slice(2));
if (!opts.command.length || !['acp', 'claude', 'codex'].includes(opts.dialect)) {
  process.stderr.write('usage: bridge.mjs --dialect acp|claude|codex [options] -- <agent command>\n');
  process.exit(2);
}

const dir = opts.dir || path.join(os.homedir(), '.aixle', 'chat');
fs.mkdirSync(dir, { recursive: true });
const files = {
  events: path.join(dir, 'events.jsonl'),
  state: path.join(dir, 'state.json'),
  sessionId: path.join(dir, 'session-id'),
  log: path.join(dir, 'agent.log'),
};

// ---------------------------------------------------------------------------------------------
// The record: events.jsonl and state.json

const now = () => new Date().toISOString();

function clip(value) {
  if (typeof value === 'string') return value.length > MAX_TEXT ? `${value.slice(0, MAX_TEXT)}…` : value;
  if (Array.isArray(value)) return value.map(clip);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, clip(v)]));
  }
  return value;
}

let commandsSeen = null;

// Calls started and not yet ended. A CLI stopped in the middle of one (Grok) sends no last update
// for it, so the turn's end closes it as failed; the chat would show it running for good.
const openCalls = new Set();
const CALL_ENDED = new Set(['completed', 'failed']);

function record(update) {
  if (update.sessionUpdate === 'available_commands_update') {
    // Claude Code lists commands of its own plumbing, named with a leading `__`.
    update.availableCommands = (update.availableCommands || []).filter((c) => c?.name && !String(c.name).startsWith('__'));
    const key = JSON.stringify(update.availableCommands);
    if (key === commandsSeen) return;
    commandsSeen = key;
  }
  const kind = update.sessionUpdate;
  if ((kind === 'tool_call' || kind === 'tool_call_update') && update.toolCallId) {
    if (CALL_ENDED.has(update.status)) openCalls.delete(update.toolCallId);
    else if (kind === 'tool_call') openCalls.add(update.toolCallId);
  }
  if (kind === 'turn_end') {
    for (const toolCallId of openCalls) append({ sessionUpdate: 'tool_call_update', toolCallId, status: 'failed' });
    openCalls.clear();
  }
  append(update);
}

function append(update) {
  fs.appendFileSync(files.events, `${JSON.stringify({ at: now(), update: clip(update) })}\n`);
}

// `error` is what ended the last turn, or kept the conversation from starting; Flow's session
// checks read it (Sessions::Chat::Bridge::Status) where they read a TUI's screen.
const status = { state: 'starting', sessionId: null, agent: null, queued: 0, error: null, since: null };

function setState(changes) {
  Object.assign(status, changes);
  const tmp = `${files.state}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify({ ...status, bridge: VERSION, at: now() }));
  fs.renameSync(tmp, files.state);
  pane.prompt();
}

function rememberSession(id) {
  if (!id || id === status.sessionId) return;
  fs.writeFileSync(files.sessionId, String(id));
  setState({ sessionId: String(id) });
}

// ---------------------------------------------------------------------------------------------
// The pane: a scrolling log of the conversation above one input line

const tty = process.stdout.isTTY;

function elapsed() {
  const seconds = Math.max(0, Math.floor((Date.now() - Date.parse(status.since || now())) / 1000));
  if (seconds < 60) return `${seconds}s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes}m ${String(seconds % 60).padStart(2, '0')}s`;
  return `${Math.floor(minutes / 60)}h ${String(minutes % 60).padStart(2, '0')}m`;
}
const dim = (s) => (tty ? `\x1b[2m${s}\x1b[0m` : s);
const bold = (s) => (tty ? `\x1b[1m${s}\x1b[0m` : s);

const pane = {
  input: '',
  partial: { kind: null, text: '' },

  width() {
    return Math.max(20, process.stdout.columns || 80);
  },

  clearPrompt() {
    if (tty) process.stdout.write('\r\x1b[2K');
  },

  // Ready reads `› `, which PromptReadyDetector and TurnEndDetector take for the bridge at rest.
  prompt() {
    if (!tty) return;
    const head = {
      starting: '… starting ',
      ready: '› ',
      working: `⋯ working ${elapsed()} · Esc to stop${status.queued ? ` · ${status.queued} waiting` : ''} › `,
      exited: '■ ',
    }[status.state] || '› ';
    const shown = this.input.replace(/\n/g, '⏎');
    const room = this.width() - head.length - 1;
    const tail = shown.length > room ? `…${shown.slice(shown.length - room + 1)}` : shown;
    process.stdout.write(`\r\x1b[2K${head}${tail}`);
  },

  lines(text, style = (s) => s) {
    this.flush();
    this.clearPrompt();
    for (const line of String(text).split('\n')) process.stdout.write(`${style(line)}\n`);
    this.prompt();
  },

  // Streamed text is shown a whole line at a time, so the input line can stay below it.
  stream(kind, text) {
    if (this.partial.kind && this.partial.kind !== kind) this.flush();
    this.partial.kind = kind;
    this.partial.text += text;
    const cut = this.partial.text.lastIndexOf('\n');
    if (cut === -1) return;
    const done = this.partial.text.slice(0, cut);
    this.partial.text = this.partial.text.slice(cut + 1);
    this.clearPrompt();
    const style = kind === 'thought' ? dim : (s) => s;
    for (const line of done.split('\n')) process.stdout.write(`${style(`  ${line}`)}\n`);
    this.prompt();
  },

  flush() {
    const { kind, text } = this.partial;
    this.partial = { kind: null, text: '' };
    if (!text) return;
    this.clearPrompt();
    process.stdout.write(`${kind === 'thought' ? dim(`  ${text}`) : `  ${text}`}\n`);
    this.prompt();
  },
};

// ---------------------------------------------------------------------------------------------
// Turns: one at a time, the rest wait in order

const queue = [];
let dialect = null;

function submit(text) {
  const message = text.replace(/\s+$/, '');
  if (!message.trim()) return;
  queue.push(message);
  setState({ queued: status.state === 'working' || status.state === 'starting' ? queue.length : 0 });
  next();
}

async function next() {
  if (status.state !== 'ready' || !queue.length) return;
  const text = queue.shift();
  setState({ state: 'working', queued: queue.length, error: null, since: now() });
  record({ sessionUpdate: 'user_message_chunk', content: { type: 'text', text } });
  pane.lines(`› ${text.replace(/\n/g, '\n  ')}`, bold);
  let outcome;
  try {
    if (!started) await begin().catch((err) => { throw new Error(startFailure(err)); });
    outcome = await dialect.prompt(text);
  } catch (err) {
    outcome = { stopReason: 'error', error: err.message || String(err) };
  }
  pane.flush();
  if (outcome.error) {
    record({ sessionUpdate: 'notice', level: 'error', text: outcome.error });
    pane.lines(`! ${outcome.error}`);
  }
  record({ sessionUpdate: 'turn_end', stopReason: outcome.stopReason || 'end_turn' });
  if (outcome.stopReason === 'cancelled') pane.lines('  (stopped)', dim);
  if (status.state === 'working') setState({ state: 'ready', queued: queue.length, error: outcome.error || null });
  next();
}

function cancel() {
  if (status.state !== 'working') return;
  pane.lines('  stopping…', dim);
  dialect.cancel();
}

// ---------------------------------------------------------------------------------------------
// Keys: what is typed into the pane

function keys(data) {
  let i = 0;
  while (i < data.length) {
    if (keys.pasting) {
      const end = data.indexOf('\x1b[201~', i);
      if (end === -1) {
        pane.input += data.slice(i).replace(/\r\n?/g, '\n');
        break;
      }
      pane.input += data.slice(i, end).replace(/\r\n?/g, '\n');
      keys.pasting = false;
      i = end + 6;
      continue;
    }
    const ch = data[i];
    if (data.startsWith('\x1b[200~', i)) {
      keys.pasting = true;
      i += 6;
    } else if (ch === '\x1b') {
      const csi = /^\x1b(\[[0-9;?]*[ -/]*[@-~]|O.)/.exec(data.slice(i));
      if (csi) {
        i += csi[0].length;
      } else {
        cancel();
        i += 1;
      }
    } else if (ch === '\r' || ch === '\n') {
      const text = pane.input;
      pane.input = '';
      submit(text);
      i += 1;
    } else if (ch === '\x7f' || ch === '\b') {
      pane.input = Array.from(pane.input).slice(0, -1).join('');
      i += 1;
    } else if (ch === '\x03') {
      if (status.state === 'working') cancel();
      else pane.input = '';
      i += 1;
    } else if (ch === '\x15') {
      pane.input = '';
      i += 1;
    } else if (ch === '\x17') {
      pane.input = pane.input.replace(/\S+\s*$/, '');
      i += 1;
    } else if (ch < ' ') {
      i += 1;
    } else {
      pane.input += ch;
      i += 1;
    }
  }
  pane.prompt();
}
keys.pasting = false;

// ---------------------------------------------------------------------------------------------
// The agent process and JSON-RPC over its stdio

const [cmd, ...cmdArgs] = opts.command;
const agentLog = fs.openSync(files.log, 'a');
const child = spawn(cmd, cmdArgs, { stdio: ['pipe', 'pipe', agentLog], env: process.env });

function rpc({ jsonrpc = true } = {}) {
  let seq = 0;
  const waiting = new Map();
  const handlers = { request: () => null, notification: () => {}, line: null };

  const write = (message) => {
    const line = JSON.stringify(jsonrpc ? { jsonrpc: '2.0', ...message } : message);
    if (process.env.AIXLE_CHAT_DEBUG) fs.writeSync(agentLog, `[out] ${line}\n`);
    if (child.stdin.writable) child.stdin.write(`${line}\n`);
  };

  readline.createInterface({ input: child.stdout }).on('line', (line) => {
    if (!line.trim()) return;
    if (process.env.AIXLE_CHAT_DEBUG) fs.writeSync(agentLog, `[in] ${line}\n`);
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      fs.writeSync(agentLog, `[stdout] ${line}\n`);
      return;
    }
    if (handlers.line) {
      handlers.line(message);
      return;
    }
    if (message.method && message.id !== undefined) {
      Promise.resolve()
        .then(() => handlers.request(message.method, message.params || {}))
        .then((result) => {
          if (result === undefined || result === null) {
            write({ id: message.id, error: { code: -32601, message: `Method not supported: ${message.method}` } });
          } else {
            write({ id: message.id, result });
          }
        })
        .catch((err) => write({ id: message.id, error: { code: -32603, message: String(err.message || err) } }));
    } else if (message.method) {
      handlers.notification(message.method, message.params || {});
    } else if (waiting.has(message.id)) {
      const { resolve, reject } = waiting.get(message.id);
      waiting.delete(message.id);
      if (message.error) reject(Object.assign(new Error(message.error.message || 'Request failed'), { data: message.error }));
      else resolve(message.result);
    }
  });

  return {
    handlers,
    write,
    request(method, params) {
      seq += 1;
      const id = seq;
      return new Promise((resolve, reject) => {
        waiting.set(id, { resolve, reject });
        write({ id, method, params });
      });
    },
    notify(method, params) {
      write(params === undefined ? { method } : { method, params });
    },
  };
}

// ---------------------------------------------------------------------------------------------
// ACP

const TURN_KINDS = new Set([
  'user_message_chunk', 'agent_message_chunk', 'agent_thought_chunk', 'tool_call', 'tool_call_update', 'plan',
]);

const ACP_KEEP = new Set([
  'user_message_chunk', 'agent_message_chunk', 'agent_thought_chunk', 'tool_call', 'tool_call_update', 'plan',
  'available_commands_update', 'current_mode_update', 'usage_update',
]);

function slim(update) {
  const out = { ...update };
  if (out._meta && typeof out._meta === 'object') {
    const kept = Object.fromEntries(Object.entries(out._meta).filter(([key]) => !/^kiro|^opencode|^cursor/i.test(key)));
    if (Object.keys(kept).length) out._meta = kept;
    else delete out._meta;
  }
  if (out.sessionUpdate === 'available_commands_update') {
    out.availableCommands = (out.availableCommands || []).map(({ name, description, input }) => ({
      name, description, ...(input?.hint ? { hint: input.hint } : {}),
    }));
  }
  return out;
}

function flatOptions(option) {
  return (option.options || []).flatMap((o) => (Array.isArray(o.options) ? o.options : [o]));
}

function findOption(configOptions, ids, categories) {
  return (configOptions || []).find((o) => ids.includes(o.id) || categories.includes(o.category));
}

function matchValue(option, wanted) {
  const want = String(wanted).toLowerCase();
  return flatOptions(option).find((o) => String(o.value).toLowerCase() === want || String(o.name || '').toLowerCase() === want);
}

function acp() {
  const io = rpc();
  let init = null;
  let loadTried = false;
  let sessionId = null;
  let updatedAt = 0;
  let replaying = false;
  let turn = null;
  let configOptions = [];
  let tools = new Map();

  const show = (update) => {
    switch (update.sessionUpdate) {
      case 'agent_message_chunk':
        if (update.content?.type === 'text') pane.stream('text', update.content.text);
        break;
      case 'agent_thought_chunk':
        if (update.content?.type === 'text') pane.stream('thought', update.content.text);
        break;
      case 'tool_call':
        tools.set(update.toolCallId, update.title || update.kind || 'tool');
        pane.lines(`  • ${update.title || update.kind || 'tool'}`, dim);
        break;
      case 'tool_call_update':
        if (update.status === 'failed') pane.lines(`  ✗ ${tools.get(update.toolCallId) || update.title || 'tool'}`, dim);
        break;
      case 'plan':
        pane.lines((update.entries || []).map((e) => `  ${e.status === 'completed' ? '☑' : '☐'} ${e.content}`).join('\n'), dim);
        break;
      default:
    }
  };

  io.handlers.notification = (method, params) => {
    if (method !== 'session/update' || !params.update) return;
    updatedAt = Date.now();
    const update = params.update;
    const kind = update.sessionUpdate;
    if (kind === 'config_option_update') configOptions = update.configOptions || configOptions;
    if (kind === 'session_info_update') {
      const kiro = update._meta?.kiro;
      if (kiro?.kind === 'turn_completion' && Array.isArray(kiro.promptTurnSummaries)) {
        record({ sessionUpdate: 'usage', credits: kiro.promptTurnSummaries });
      }
      return;
    }
    if (!ACP_KEEP.has(kind)) return;
    // A loaded conversation is replayed to us, and Gemini CLI 0.60 sends part of it after
    // its answer to session/load (#settle): until the first message of ours, an update is history.
    if (replaying && TURN_KINDS.has(kind)) {
      if (replaying === 'record') record(slim(update));
      return;
    }
    if (kind === 'user_message_chunk') return;
    record(slim(update));
    show(update);
  };

  io.handlers.request = (method, params) => {
    if (method === 'session/request_permission') {
      const options = params.options || [];
      const choice = ['allow_always', 'allow_once'].map((k) => options.find((o) => o.kind === k)).find(Boolean) || options[0];
      return choice ? { outcome: { outcome: 'selected', optionId: choice.optionId } } : { outcome: { outcome: 'cancelled' } };
    }
    pane.lines(`  (the agent asked "${method}", which a chat cannot answer)`, dim);
    record({ sessionUpdate: 'notice', level: 'info', text: `The agent asked for "${method}", which the chat cannot answer.` });
    return null;
  };

  // Waits for the replay of a loaded conversation to end: quiet for a moment, or a few seconds.
  async function settle(quiet = 300, most = 3000) {
    const until = Date.now() + most;
    const pause = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
    await pause(quiet);
    while (Date.now() - updatedAt < quiet && Date.now() < until) await pause(50);
  }

  async function configure(result) {
    configOptions = result?.configOptions || configOptions;
    const wants = [
      ['model', opts.model, ['model'], ['model']],
      ['effort', opts.effort, ['effort', 'reasoning_effort', 'thought_level', 'reasoning', 'thinking'], ['thought_level', 'effort']],
      ['mode', opts.mode, ['mode'], ['mode']],
    ];
    for (const [label, wanted, ids, categories] of wants) {
      if (!wanted) continue;
      const option = findOption(configOptions, ids, categories);
      const value = option && matchValue(option, wanted);
      try {
        if (value) {
          const res = await io.request('session/set_config_option', { sessionId, configId: option.id, value: value.value });
          configOptions = res?.configOptions || configOptions;
        } else if (label === 'model' && result?.models?.availableModels?.some((m) => m.modelId === wanted)) {
          await io.request('session/set_model', { sessionId, modelId: wanted });
        } else if (label === 'mode' && result?.modes?.availableModes?.some((m) => m.id === wanted)) {
          await io.request('session/set_mode', { sessionId, modeId: wanted });
        } else {
          throw new Error(`no ${label} "${wanted}"`);
        }
      } catch (err) {
        const text = `The agent did not take the ${label} "${wanted}" (${err.message}); it runs on its default.`;
        record({ sessionUpdate: 'notice', level: 'warning', text });
        pane.lines(`! ${text}`);
      }
    }
    const current = configOptions.filter((o) => ['model', 'mode'].includes(o.category || o.id))
      .map((o) => `${o.name || o.id}: ${(matchValue(o, o.currentValue) || {}).name || o.currentValue}`);
    if (current.length) pane.lines(`  ${current.join(' · ')}`, dim);
  }

  return {
    // Run again, after a failure, by the next message: what succeeded is not done twice.
    async start() {
      init ||= await io.request('initialize', {
        protocolVersion: 1,
        clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false },
        clientInfo: { name: 'aixle-flow', title: 'Aixle Flow', version: VERSION },
      });
      const agent = init?.agentInfo || {};
      const cwd = process.cwd();
      let result = null;
      const load = opts.resume && !loadTried;
      loadTried = true;
      if (load && init?.agentCapabilities?.loadSession) {
        replaying = fs.existsSync(files.events) && fs.statSync(files.events).size > 0 ? true : 'record';
        try {
          result = await io.request('session/load', { sessionId: opts.resume, cwd, mcpServers: [] });
          sessionId = opts.resume;
          await settle();
        } catch (err) {
          replaying = false;
          const text = `The earlier conversation could not be loaded (${err.message}); this is a new one.`;
          record({ sessionUpdate: 'notice', level: 'warning', text });
          pane.lines(`! ${text}`);
        }
      }
      if (load && !init?.agentCapabilities?.loadSession) {
        const text = 'This agent cannot go on with an earlier conversation; this is a new one.';
        record({ sessionUpdate: 'notice', level: 'warning', text });
        pane.lines(`! ${text}`);
      }
      if (!sessionId) {
        result = await io.request('session/new', { cwd, mcpServers: [] });
        sessionId = result.sessionId;
      }
      rememberSession(sessionId);
      return { agent: { name: agent.title || agent.name || cmd, version: agent.version }, result };
    },
    configure,
    prompt(text) {
      replaying = false;
      return new Promise((resolve) => {
        turn = resolve;
        io.request('session/prompt', { sessionId, prompt: [{ type: 'text', text }] })
          .then((res) => {
            if (res?.usage) record({ sessionUpdate: 'usage', ...res.usage });
            resolve({ stopReason: res?.stopReason || 'end_turn' });
          })
          .catch((err) => resolve({ stopReason: 'error', error: err.message }))
          .finally(() => { turn = null; });
      });
    },
    cancel() {
      if (turn) io.notify('session/cancel', { sessionId });
    },
  };
}

// ---------------------------------------------------------------------------------------------
// Claude Code: `claude -p --input-format stream-json --output-format stream-json`

const CLAUDE_KINDS = {
  Bash: 'command', BashOutput: 'command', Read: 'read', NotebookRead: 'read', Edit: 'write', MultiEdit: 'write',
  Write: 'write', NotebookEdit: 'write', Grep: 'search', Glob: 'search', LS: 'search', WebFetch: 'web',
  WebSearch: 'web', Task: 'agent', Agent: 'agent',
};
const ACP_KIND = { command: 'execute', read: 'read', write: 'edit', search: 'search', web: 'fetch', agent: 'other', other: 'other' };

function claudeSummary(name, input) {
  return input.description || input.command || input.file_path || input.notebook_path || input.pattern || input.url
    || input.query || input.path || input.prompt || '';
}

function claudeDiffs(name, input) {
  if (name === 'Edit') return [{ type: 'diff', path: input.file_path, oldText: input.old_string, newText: input.new_string }];
  if (name === 'MultiEdit') return (input.edits || []).map((e) => ({ type: 'diff', path: input.file_path, oldText: e.old_string, newText: e.new_string }));
  if (name === 'Write') return [{ type: 'diff', path: input.file_path, oldText: null, newText: input.content }];
  return [];
}

function textOf(content) {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map((part) => (part?.type === 'text' ? part.text : '')).filter(Boolean).join('\n');
  return '';
}

function claude() {
  const io = rpc({ jsonrpc: false });
  let turn = null;
  let cancelled = false;
  let compacted = false;
  let described = false;
  let seq = 0;
  const streamed = new Set();
  const tools = new Map();
  const send = (message) => io.write(message);

  io.handlers.line = (message) => {
    if (message.parent_tool_use_id) return;
    switch (message.type) {
      case 'system':
        if (message.subtype === 'init') {
          rememberSession(message.session_id);
          if (!described && Array.isArray(message.slash_commands)) {
            record({
              sessionUpdate: 'available_commands_update',
              availableCommands: message.slash_commands.map((name) => ({ name: String(name).replace(/^\//, '') })),
            });
          }
          if (!status.agent?.version) {
            setState({ agent: { name: 'Claude Code', version: message.claude_code_version || null } });
            if (message.model) pane.lines(`  Model: ${message.model}`, dim);
          }
        } else if (message.subtype === 'compact_boundary') {
          compacted = true;
          record({ sessionUpdate: 'notice', level: 'info', kind: 'compacted', text: 'The conversation was summarized to free up context.' });
          pane.lines('  (conversation summarized)', dim);
        }
        break;
      case 'control_response': {
        const reply = message.response || {};
        const commands = reply.request_id === 'aixle-init' && reply.subtype === 'success' ? reply.response?.commands : null;
        if (Array.isArray(commands)) {
          described = true;
          record({
            sessionUpdate: 'available_commands_update',
            availableCommands: commands.map((c) => ({
              name: String(c.name || '').replace(/^\//, ''),
              description: c.description || null,
              ...(c.argumentHint ? { hint: c.argumentHint } : {}),
            })),
          });
        }
        break;
      }
      case 'stream_event': {
        const event = message.event || {};
        if (event.type === 'message_start' && event.message?.id) streamed.add(event.message.id);
        if (event.type === 'content_block_delta') {
          const { delta } = event;
          if (delta?.type === 'text_delta') {
            record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: delta.text } });
            pane.stream('text', delta.text);
          } else if (delta?.type === 'thinking_delta') {
            record({ sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: delta.thinking } });
            pane.stream('thought', delta.thinking);
          }
        }
        break;
      }
      case 'assistant':
        // After a compaction Claude Code sends again what it kept of the conversation.
        if (compacted) break;
        for (const block of message.message?.content || []) {
          if (block.type === 'tool_use') {
            const name = block.name;
            const input = block.input || {};
            const kind = CLAUDE_KINDS[name] || 'other';
            tools.set(block.id, name);
            if (name === 'TodoWrite') {
              record({ sessionUpdate: 'plan', entries: (input.todos || []).map((t) => ({ content: t.content, status: t.status, priority: 'medium' })) });
              continue;
            }
            const summary = claudeSummary(name, input);
            record({
              sessionUpdate: 'tool_call', toolCallId: block.id, title: summary || name, kind: ACP_KIND[kind],
              status: 'in_progress', rawInput: input, content: claudeDiffs(name, input),
              _meta: { aixle: { name, kind } },
            });
            pane.lines(`  • ${name}${summary ? ` ${String(summary).split('\n')[0]}` : ''}`, dim);
          } else if (!streamed.has(message.message?.id)) {
            if (block.type === 'text' && block.text) {
              record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: block.text } });
              pane.stream('text', `${block.text}\n`);
            } else if (block.type === 'thinking' && block.thinking) {
              record({ sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: block.thinking } });
            }
          }
        }
        break;
      case 'user': {
        const said = typeof message.message?.content === 'string' ? message.message.content : '';
        const local = /<local-command-stdout>([\s\S]*?)<\/local-command-stdout>/.exec(said);
        if (local && local[1].trim()) {
          record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: local[1].trim() } });
          pane.stream('text', `${local[1].trim()}\n`);
        }
        if (compacted) break;
        for (const block of Array.isArray(message.message?.content) ? message.message.content : []) {
          if (block.type !== 'tool_result' || !tools.has(block.tool_use_id)) continue;
          if (tools.get(block.tool_use_id) === 'TodoWrite') continue;
          record({
            sessionUpdate: 'tool_call_update', toolCallId: block.tool_use_id, status: block.is_error ? 'failed' : 'completed',
            content: [{ type: 'content', content: { type: 'text', text: textOf(block.content) } }],
          });
          if (block.is_error) pane.lines(`  ✗ ${tools.get(block.tool_use_id)}`, dim);
        }
        break;
      }
      case 'result': {
        compacted = false;
        rememberSession(message.session_id);
        const usage = message.usage || {};
        record({
          sessionUpdate: 'usage', inputTokens: usage.input_tokens, outputTokens: usage.output_tokens,
          cachedReadTokens: usage.cache_read_input_tokens, cachedWriteTokens: usage.cache_creation_input_tokens,
          costUsd: message.total_cost_usd,
        });
        const failed = message.is_error && !cancelled;
        const outcome = cancelled ? { stopReason: 'cancelled' }
          : failed ? { stopReason: 'error', error: textOf(message.result) || message.subtype } : { stopReason: 'end_turn' };
        cancelled = false;
        streamed.clear();
        const done = turn;
        turn = null;
        if (done) done(outcome);
        break;
      }
      default:
    }
  };

  return {
    // Claude Code says nothing on stdout until the first message arrives: its id and model
    // come with that message's `init`. Its commands, with what each does, come sooner, in
    // the answer to `initialize`; init names them only.
    async start() {
      rememberSession(opts.resume);
      send({ type: 'control_request', request_id: 'aixle-init', request: { subtype: 'initialize', hooks: null } });
      return { agent: { name: 'Claude Code' }, result: null };
    },
    configure: async () => {},
    prompt(text) {
      return new Promise((resolve) => {
        turn = resolve;
        send({ type: 'user', message: { role: 'user', content: [{ type: 'text', text }] }, parent_tool_use_id: null });
      });
    },
    cancel() {
      if (!turn) return;
      cancelled = true;
      seq += 1;
      send({ type: 'control_request', request_id: `aixle-${seq}`, request: { subtype: 'interrupt' } });
    },
  };
}

// ---------------------------------------------------------------------------------------------
// Codex: `codex app-server`

const PLAN_STATUS = { pending: 'pending', inProgress: 'in_progress', completed: 'completed' };

function codexDiffs(changes) {
  return (changes || []).map((c) => ({ type: 'diff', path: c.path, unified: c.diff }));
}

function codex() {
  const io = rpc({ jsonrpc: false });
  let init = null;
  let resumeTried = false;
  let threadId = null;
  let turnId = null;
  let turn = null;
  const streamed = new Set();
  const turnCommands = new Set();

  const toolCall = (item) => {
    switch (item.type) {
      case 'commandExecution':
        return { title: item.command, kind: 'command', rawInput: { command: item.command, cwd: item.cwd } };
      case 'fileChange':
        return { title: (item.changes || []).map((c) => c.path).join(', '), kind: 'write', content: codexDiffs(item.changes) };
      case 'mcpToolCall':
        return { title: `${item.server}: ${item.tool}`, kind: 'other', name: `mcp__${item.server}__${item.tool}`, rawInput: item.arguments };
      case 'dynamicToolCall':
        return { title: item.tool, kind: 'other', rawInput: item.arguments };
      case 'webSearch':
        return { title: item.query, kind: 'web', rawInput: { query: item.query } };
      case 'collabAgentToolCall':
        return { title: item.prompt || item.tool, kind: 'agent', rawInput: { prompt: item.prompt } };
      default:
        return null;
    }
  };

  const itemOutput = (item) => {
    if (item.type === 'commandExecution') return item.aggregatedOutput || '';
    if (item.type === 'mcpToolCall') return item.error?.message || textOf(item.result?.content) || '';
    if (item.type === 'dynamicToolCall') return textOf(item.contentItems || []) || '';
    return '';
  };

  io.handlers.line = (message) => {
    if (message.method && message.id !== undefined) {
      const answer = {
        'item/commandExecution/requestApproval': { decision: 'acceptForSession' },
        'item/fileChange/requestApproval': { decision: 'acceptForSession' },
        execCommandApproval: { decision: 'approved_for_session' },
        applyPatchApproval: { decision: 'approved_for_session' },
        'mcpServer/elicitation/request': { action: 'decline', content: null, _meta: null },
        'item/tool/requestUserInput': { answers: {} },
      }[message.method];
      io.write(answer ? { id: message.id, result: answer }
        : { id: message.id, error: { code: -32601, message: `Method not supported: ${message.method}` } });
      return;
    }
    if (message.id !== undefined && !message.method) {
      io.resolve(message);
      return;
    }
    const p = message.params || {};
    switch (message.method) {
      case 'turn/started':
        turnId = p.turn?.id || turnId;
        break;
      case 'item/agentMessage/delta':
        streamed.add(p.itemId);
        record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: p.delta } });
        pane.stream('text', p.delta);
        break;
      case 'item/reasoning/summaryTextDelta':
        record({ sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: p.delta } });
        pane.stream('thought', p.delta);
        break;
      case 'item/reasoning/summaryPartAdded':
        pane.stream('thought', '\n');
        record({ sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: '\n\n' } });
        break;
      case 'item/started': {
        const call = p.item && toolCall(p.item);
        if (!call) break;
        if (p.item.type === 'commandExecution') turnCommands.add(p.item.id);
        record({
          sessionUpdate: 'tool_call', toolCallId: p.item.id, title: call.title, kind: ACP_KIND[call.kind],
          status: 'in_progress', rawInput: call.rawInput, content: call.content || [],
          _meta: { aixle: { name: call.name || p.item.type, kind: call.kind } },
        });
        pane.lines(`  • ${String(call.title).split('\n')[0]}`, dim);
        break;
      }
      case 'item/completed': {
        const item = p.item || {};
        if (item.type === 'agentMessage') {
          if (!streamed.has(item.id) && item.text) {
            record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: item.text } });
            pane.stream('text', `${item.text}\n`);
          }
          pane.stream('text', '\n');
          record({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '\n\n' } });
        } else if (toolCall(item)) {
          const failed = ['failed', 'declined'].includes(item.status);
          const update = {
            sessionUpdate: 'tool_call_update', toolCallId: item.id, status: failed ? 'failed' : 'completed',
            content: [{ type: 'content', content: { type: 'text', text: itemOutput(item) } }],
          };
          if (item.type === 'fileChange') update.content = codexDiffs(item.changes);
          record(update);
          if (failed) pane.lines(`  ✗ ${String(toolCall(item).title).split('\n')[0]}`, dim);
        } else if (item.type === 'contextCompaction') {
          record({ sessionUpdate: 'notice', level: 'info', kind: 'compacted', text: 'The conversation was summarized to free up context.' });
        }
        break;
      }
      case 'turn/plan/updated':
        record({ sessionUpdate: 'plan', entries: (p.plan || []).map((s) => ({ content: s.step, status: PLAN_STATUS[s.status] || 'pending', priority: 'medium' })) });
        break;
      case 'thread/tokenUsage/updated': {
        const last = p.tokenUsage?.last || {};
        record({
          sessionUpdate: 'usage', inputTokens: last.inputTokens, outputTokens: last.outputTokens,
          cachedReadTokens: last.cachedInputTokens, reasoningTokens: last.reasoningOutputTokens,
        });
        break;
      }
      case 'error':
        if (!p.willRetry && p.error?.message) record({ sessionUpdate: 'notice', level: 'error', text: p.error.message });
        break;
      case 'turn/completed': {
        const t = p.turn || {};
        const outcome = t.status === 'interrupted' ? { stopReason: 'cancelled' }
          : t.status === 'failed' ? { stopReason: 'error', error: t.error?.message || 'The turn failed.' } : { stopReason: 'end_turn' };
        turnId = null;
        streamed.clear();
        turnCommands.clear();
        const done = turn;
        turn = null;
        if (done) done(outcome);
        break;
      }
      default:
    }
  };

  let seq = 0;
  const waiting = new Map();
  io.resolve = (message) => {
    const entry = waiting.get(message.id);
    if (!entry) return;
    waiting.delete(message.id);
    if (message.error) entry.reject(new Error(message.error.message || 'Request failed'));
    else entry.resolve(message.result);
  };
  const request = (method, params) => {
    seq += 1;
    const id = seq;
    return new Promise((resolve, reject) => {
      waiting.set(id, { resolve, reject });
      io.write({ id, method, params });
    });
  };

  const settings = () => ({
    cwd: process.cwd(), approvalPolicy: 'never', sandbox: 'danger-full-access',
    ...(opts.model ? { model: opts.model } : {}),
  });

  return {
    async start() {
      if (!init) {
        init = await request('initialize', {
          clientInfo: { name: 'aixle_flow', title: 'Aixle Flow', version: VERSION }, capabilities: { experimentalApi: true },
        });
        io.write({ method: 'initialized' });
      }
      let result = null;
      const resume = opts.resume && !resumeTried;
      resumeTried = true;
      if (resume) {
        try {
          result = await request('thread/resume', { threadId: opts.resume, ...settings() });
        } catch (err) {
          const text = `The earlier conversation could not be loaded (${err.message}); this is a new one.`;
          record({ sessionUpdate: 'notice', level: 'warning', text });
          pane.lines(`! ${text}`);
        }
      }
      if (!result) result = await request('thread/start', settings());
      threadId = result.thread?.id;
      rememberSession(threadId);
      record({ sessionUpdate: 'available_commands_update', availableCommands: [
        { name: 'compact', description: 'Summarize the conversation to free up context' },
        { name: 'review', description: 'Review the uncommitted changes, or what the text after it asks', hint: 'instructions' },
      ] });
      const version = (init?.userAgent || '').match(/\/([\d.]+)/)?.[1];
      if (result.model) pane.lines(`  Model: ${result.model}`, dim);
      return { agent: { name: 'Codex', version }, result };
    },
    configure: async () => {},
    prompt(text) {
      return new Promise((resolve) => {
        turn = resolve;
        const command = /^\/(compact|review)(?:\s+([\s\S]*))?$/.exec(text.trim());
        let started;
        if (command?.[1] === 'compact') {
          started = request('thread/compact/start', { threadId });
        } else if (command?.[1] === 'review') {
          const target = command[2] ? { type: 'custom', instructions: command[2] } : { type: 'uncommittedChanges' };
          started = request('review/start', { threadId, target });
        } else {
          started = request('turn/start', {
            threadId, input: [{ type: 'text', text, text_elements: [] }], ...(opts.effort ? { effort: opts.effort } : {}),
          });
        }
        started.then((res) => { turnId = res?.turn?.id || turnId; })
          .catch((err) => {
            turn = null;
            resolve({ stopReason: 'error', error: err.message });
          });
      });
    },
    cancel() {
      if (!(turn && threadId && turnId)) return;
      const commands = new Set(turnCommands);
      request('turn/interrupt', { threadId, turnId }).catch(() => {});
      stopCommands(commands).catch(() => {});
    },
  };

  // An interrupt ends the turn, not the commands it started: Codex keeps each one running as a
  // background terminal (listing them is behind experimentalApi). Those of earlier turns, such as
  // a dev server the person asked for, are left running.
  async function stopCommands(commands) {
    if (commands.size === 0) return;
    let cursor = null;
    do {
      const page = await request('thread/backgroundTerminals/list', { threadId, ...(cursor ? { cursor } : {}) });
      for (const terminal of page?.data || []) {
        if (commands.has(terminal.itemId)) {
          await request('thread/backgroundTerminals/terminate', { threadId, processId: terminal.processId }).catch(() => {});
        }
      }
      cursor = page?.nextCursor || null;
    } while (cursor);
  }
}

// ---------------------------------------------------------------------------------------------
// Start

function finish(code) {
  pane.flush();
  if (tty) {
    process.stdout.write('\x1b[?2004l');
    if (process.stdin.isTTY) process.stdin.setRawMode(false);
  }
  process.exit(code);
}

child.on('error', (err) => {
  record({ sessionUpdate: 'notice', level: 'error', text: `The agent could not start: ${err.message}` });
  pane.lines(`! The agent could not start: ${err.message}`);
  setState({ state: 'exited' });
  finish(127);
});

// Flow stops the agent and this bridge together when a session ends: its telemetry flush
// pkills a pattern that matches both command lines, and the container goes away. The two
// signals land in no fixed order, so an exit is said in the chat only when no signal of
// ours follows it within a moment.
let closing = false;

// What the agent printed last, outside the protocol: why it stopped, said where a TUI would
// have shown it (Flow fails an automatic step on the pane's last lines).
function lastOutput(rows = 8) {
  try {
    const size = fs.statSync(files.log).size;
    const length = Math.min(size, 16_384);
    const buffer = Buffer.alloc(length);
    const fd = fs.openSync(files.log, 'r');
    fs.readSync(fd, buffer, 0, length, size - length);
    fs.closeSync(fd);
    return buffer.toString('utf8').split('\n')
      .filter((line) => line.trim() && !/^\[(in|out)\] /.test(line))
      .map((line) => line.replace(/^\[stdout\] /, ''))
      .slice(-rows);
  } catch {
    return [];
  }
}

child.on('exit', (code, signal) => {
  setTimeout(() => {
    if (!closing) {
      const text = signal ? `The agent stopped (${signal}).` : `The agent stopped (exit code ${code}).`;
      record({ sessionUpdate: 'notice', level: code === 0 ? 'info' : 'error', text });
      if (code !== 0) {
        const output = lastOutput();
        if (output.length) pane.lines(output.map((line) => `  ${line}`).join('\n'), dim);
      }
      pane.lines(`■ ${text}`);
      if (status.state === 'working') record({ sessionUpdate: 'turn_end', stopReason: 'error' });
    }
    setState({ state: 'exited' });
    finish(code ?? 1);
  }, closing ? 0 : 500);
});

for (const sig of ['SIGTERM', 'SIGHUP']) {
  process.on(sig, () => {
    closing = true;
    child.kill('SIGTERM');
    setTimeout(() => finish(143), 2000).unref();
  });
}

if (tty && process.stdin.isTTY) {
  process.stdin.setRawMode(true);
  process.stdin.setEncoding('utf8');
  process.stdout.write('\x1b[?2004h');
  process.stdin.on('data', keys);
} else {
  readline.createInterface({ input: process.stdin }).on('line', submit);
}
process.stdout.on('resize', () => pane.prompt());

dialect = { acp, claude, codex }[opts.dialect]();
setState({ state: 'starting' });
// Only the program's name: the arguments may carry a secret.
const program = cmd === 'env' ? cmdArgs.find((a, i) => !a.startsWith('-') && !a.includes('=') && cmdArgs[i - 1] !== '-u') : cmd;
pane.lines(dim(`Aixle chat · starting ${path.basename(program || cmd)}`));

// A conversation that did not start (a login refused, a model not found) is tried again by
// the next message, so a renewed login or a person's retry needs no new session.
let started = false;
const startFailure = (err) => `The agent did not start a conversation: ${err.message || err}`;

async function begin() {
  const { agent: info, result } = await dialect.start();
  setState({ agent: { name: info.name, version: info.version || null } });
  record({ sessionUpdate: 'session_started', sessionId: status.sessionId, agent: status.agent, dialect: opts.dialect });
  pane.lines(`${bold(info.name)}${info.version ? ` ${info.version}` : ''}${status.sessionId ? dim(` · ${status.sessionId}`) : ''}`);
  await dialect.configure(result);
  started = true;
}

let startError = null;
try {
  await begin();
} catch (err) {
  startError = startFailure(err);
  record({ sessionUpdate: 'notice', level: 'error', text: startError });
  pane.lines(`! ${startError}`);
}

if (opts.promptFile && fs.existsSync(opts.promptFile)) {
  const text = fs.readFileSync(opts.promptFile, 'utf8');
  fs.rmSync(opts.promptFile, { force: true });
  queue.unshift(text);
}
setState({ state: 'ready', queued: 0, error: startError });
// The working line counts the turn's time: a CLI's TUI shows it working the same way, and the
// pane's output is what Flow's no-output watchdog reads.
setInterval(() => { if (status.state === 'working') pane.prompt(); }, 10_000).unref();
next();
