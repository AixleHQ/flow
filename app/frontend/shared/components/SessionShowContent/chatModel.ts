// The shape Sessions::Chat answers with (app/services/sessions/chat.rb), and how the view
// groups it: turns of the person and of the agent, the agent's work folded into steps.

export type ToolKind = 'command' | 'write' | 'read' | 'search' | 'web' | 'agent' | 'other';

/**
 * `chunk`: a piece of streamed text (ACP CLIs write a message as many chunks). Consecutive
 * chunks of one message are one message, even when they came in different reads.
 */
interface MessageEntry {
  id: string;
  type: 'message';
  role: 'user' | 'agent';
  text: string;
  at: string | null;
  chunk?: boolean;
}
interface ThinkingEntry {
  id: string;
  type: 'thinking';
  text: string;
  at: string | null;
  chunk?: boolean;
}
export interface ToolEntry {
  id: string;
  type: 'tool';
  kind: ToolKind;
  name: string;
  summary: string | null;
  detail: string | null;
  diff: string | null;
  status: 'running' | 'done' | 'failed';
  output: string | null;
  at: string | null;
}
export interface PlanEntry {
  id: string;
  type: 'plan';
  items: { text: string; status: string }[];
  at: string | null;
}
interface NoticeEntry {
  id: string;
  type: 'notice';
  text: string;
  at: string | null;
}
export type ChatEntry = MessageEntry | ThinkingEntry | ToolEntry | PlanEntry | NoticeEntry;

/** A command the CLI takes after a `/`, as it listed it. */
export interface ChatCommand {
  name: string;
  description: string | null;
  hint: string | null;
}

/** A tool call from an earlier read, finished in this one. */
interface ToolUpdate {
  id: string;
  status: ToolEntry['status'];
  output: string | null;
}

/**
 * One read. With `reset` it is the whole conversation; otherwise only what changed since the
 * read whose `cursor` was sent back: new entries, entries read again (same id), and updates.
 */
export interface ChatResponse {
  status: 'ok' | 'unavailable';
  live: boolean;
  entries: ChatEntry[];
  updates: ToolUpdate[];
  /** The CLI's commands as it last listed them; null when this read saw no list. */
  commands: ChatCommand[] | null;
  cursor: string | null;
  reset: boolean;
}

export interface ChatState {
  live: boolean;
  entries: ChatEntry[];
  commands: ChatCommand[];
}

/** The conversation after one more read. The same object when the read changed nothing. */
export function mergeChat(prev: ChatState | null, res: ChatResponse): ChatState {
  if (
    prev &&
    !res.reset &&
    res.entries.length === 0 &&
    res.updates.length === 0 &&
    !res.commands &&
    prev.live === res.live
  ) {
    return prev;
  }
  const entries = res.reset || !prev ? [] : [...prev.entries];
  const index = new Map(entries.map((e, i) => [e.id, i]));
  for (const entry of res.entries) {
    const at = index.get(entry.id);
    if (at === undefined) {
      index.set(entry.id, entries.length);
      entries.push(entry);
    } else {
      entries[at] = settled(entries[at], entry);
    }
  }
  for (const update of res.updates) {
    const at = index.get(update.id);
    const entry = at === undefined ? null : entries[at];
    if (entry?.type === 'tool') entries[at!] = { ...entry, status: update.status, output: update.output };
  }
  const commands = res.commands ?? (res.reset || !prev ? [] : prev.commands);
  return { live: res.live, entries, commands };
}

/** The commands a message starting with `/` may be on its way to, the closest first. */
export function commandsFor(text: string, commands: ChatCommand[]): ChatCommand[] {
  if (!text.startsWith('/') || text.includes('\n')) return [];
  const typed = text.slice(1).toLowerCase();
  const starts = commands.filter((c) => c.name.toLowerCase().startsWith(typed));
  // Past a space only a command's own subcommands fit (Gemini's `memory` → `memory show`);
  // otherwise the text is the command's argument.
  if (typed.includes(' ')) return starts;
  const contains = commands.filter((c) => !starts.includes(c) && c.name.toLowerCase().includes(typed));
  return [...starts, ...contains];
}

/** The command a message starts with, the longest the CLI listed that fits, and the rest. */
export function leadingCommand(text: string, commands: ChatCommand[]): { name: string; rest: string } | null {
  if (!text.startsWith('/')) return null;
  const body = text.slice(1);
  const found = commands
    .filter((c) => body === c.name || body.startsWith(`${c.name} `) || body.startsWith(`${c.name}\n`))
    .sort((a, b) => b.name.length - a.name.length)[0];
  return found ? { name: found.name, rest: body.slice(found.name.length) } : null;
}

/** A call written again as it settles keeps the result an earlier read already had. */
function settled(previous: ChatEntry, next: ChatEntry): ChatEntry {
  if (previous.type !== 'tool' || next.type !== 'tool' || next.output || !previous.output) return next;
  return { ...next, output: previous.output, status: previous.status === 'failed' ? 'failed' : next.status };
}

/** Quick while the agent is busy, slower while nothing happens. */
export function nextPollDelay(previous: number, changed: boolean): number {
  return changed ? 2000 : Math.min(Math.round(previous * 1.5), 15000);
}

export type Step =
  | { kind: 'explore'; id: string; tools: ToolEntry[] }
  | { kind: 'tool'; id: string; tool: ToolEntry }
  | { kind: 'thinking'; id: string; entry: ThinkingEntry };

export type Block =
  | { kind: 'text'; id: string; entry: MessageEntry }
  | { kind: 'work'; id: string; steps: Step[]; startedAt: string | null; endedAt: string | null }
  | { kind: 'plan'; id: string; entry: PlanEntry };

export type Turn =
  | { kind: 'user'; id: string; entry: MessageEntry }
  | { kind: 'agent'; id: string; at: string | null; blocks: Block[] }
  | { kind: 'notice'; id: string; entry: NoticeEntry };

export type AgentTurn = Extract<Turn, { kind: 'agent' }>;

const EXPLORING: ToolKind[] = ['read', 'search'];

function joinChunk(turns: Turn[], agent: AgentTurn | null, entry: ChatEntry): boolean {
  if ((entry.type !== 'message' && entry.type !== 'thinking') || !entry.chunk) return false;
  const join = <T extends MessageEntry | ThinkingEntry>(previous: T): T => ({
    ...previous,
    text: previous.text + entry.text,
  });

  if (entry.type === 'message' && entry.role === 'user') {
    const last = turns.at(-1);
    if (last?.kind !== 'user' || !last.entry.chunk) return false;
    last.entry = join(last.entry);
    return true;
  }
  const block = agent?.blocks.at(-1);
  if (entry.type === 'message' && block?.kind === 'text' && block.entry.chunk) {
    block.entry = join(block.entry);
    return true;
  }
  const step = block?.kind === 'work' ? block.steps.at(-1) : undefined;
  if (entry.type === 'thinking' && step?.kind === 'thinking' && step.entry.chunk) {
    step.entry = join(step.entry);
    return true;
  }
  return false;
}

/** The blocks without their plans, the work on either side of a plan joined again. */
function withoutPlans(blocks: Block[]): Block[] {
  const kept: Block[] = [];
  for (const block of blocks) {
    if (block.kind === 'plan') continue;
    const last = kept.at(-1);
    if (block.kind === 'work' && last?.kind === 'work') {
      kept[kept.length - 1] = { ...last, steps: [...last.steps, ...block.steps], endedAt: block.endedAt };
    } else {
      kept.push(block);
    }
  }
  return kept;
}

/**
 * Everything the agent says and does between two messages of the person is one turn. Inside
 * it, consecutive steps are one stretch of work, and consecutive reads and searches one step.
 */
export function buildTurns(entries: ChatEntry[]): Turn[] {
  const turns: Turn[] = [];
  let agent: AgentTurn | null = null;
  const closeWork = (at: string | null) => {
    const last = agent?.blocks.at(-1);
    if (last?.kind === 'work' && at) last.endedAt = at;
  };

  for (const entry of entries) {
    if (joinChunk(turns, agent, entry)) continue;

    if (entry.type === 'notice' || (entry.type === 'message' && entry.role === 'user')) {
      closeWork(entry.at);
      agent = null;
      turns.push(
        entry.type === 'notice' ? { kind: 'notice', id: entry.id, entry } : { kind: 'user', id: entry.id, entry },
      );
      continue;
    }

    if (!agent) {
      agent = { kind: 'agent', id: entry.id, at: entry.at, blocks: [] };
      turns.push(agent);
    }

    if (entry.type === 'message') {
      closeWork(entry.at);
      agent.blocks.push({ kind: 'text', id: entry.id, entry });
      continue;
    }

    // An agent rewrites its plan as it goes; one turn shows the latest, where it was written.
    if (entry.type === 'plan') {
      closeWork(entry.at);
      agent.blocks = withoutPlans(agent.blocks);
      agent.blocks.push({ kind: 'plan', id: entry.id, entry });
      continue;
    }

    let work = agent.blocks.at(-1);
    if (work?.kind !== 'work') {
      work = { kind: 'work', id: entry.id, steps: [], startedAt: entry.at, endedAt: entry.at };
      agent.blocks.push(work);
    }
    work.endedAt = entry.at ?? work.endedAt;

    if (entry.type === 'thinking') {
      work.steps.push({ kind: 'thinking', id: entry.id, entry });
    } else if (EXPLORING.includes(entry.kind)) {
      const last = work.steps.at(-1);
      if (last?.kind === 'explore') last.tools.push(entry);
      else work.steps.push({ kind: 'explore', id: entry.id, tools: [entry] });
    } else {
      work.steps.push({ kind: 'tool', id: entry.id, tool: entry });
    }
  }
  return turns;
}

export function fileName(path: string | null): string | null {
  if (!path) return null;
  return path.includes('/') ? (path.split('/').filter(Boolean).pop() ?? path) : path;
}

export function diffStat(diff: string | null): { added: number; removed: number } {
  let added = 0;
  let removed = 0;
  for (const line of (diff ?? '').split('\n')) {
    if (line.startsWith('+')) added += 1;
    else if (line.startsWith('-')) removed += 1;
  }
  return { added, removed };
}

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

const SERVICE_NAMES: Record<string, string> = { 'aixle-tools': 'Flow' };

function hostOf(value: string): string | null {
  try {
    return new URL(value).host;
  } catch {
    return null;
  }
}

/** One line for a step, in the words of someone watching, not of the tool. */
export function toolLabel(tool: ToolEntry): string {
  const summary = tool.summary ?? '';
  switch (tool.kind) {
    case 'command':
      return summary || 'Ran a command';
    case 'write': {
      const name = fileName(tool.summary) ?? 'a file';
      return /(^|_)(write|create)/i.test(tool.name) ? `Wrote ${name}` : `Edited ${name}`;
    }
    case 'read':
      return `Read ${fileName(tool.summary) ?? 'a file'}`;
    case 'search':
      return summary ? `Searched for ${summary}` : 'Searched the files';
    case 'web': {
      const host = hostOf(summary);
      if (host) return `Opened ${host}`;
      return summary ? `Searched the web for ${summary}` : 'Searched the web';
    }
    case 'agent':
      return summary ? `Asked a helper to ${summary.charAt(0).toLowerCase()}${summary.slice(1)}` : 'Asked a helper';
    default: {
      const mcp = /^mcp__(.+?)__(.+)$/.exec(tool.name);
      if (mcp) return `Used ${SERVICE_NAMES[mcp[1]] ?? mcp[1]}: ${mcp[2].replaceAll('_', ' ')}`;
      return `Used ${tool.name}`;
    }
  }
}

export function exploreLabel(tools: ToolEntry[]): string {
  if (tools.length === 1) return toolLabel(tools[0]);
  const files = new Set(tools.filter((t) => t.kind === 'read').map((t) => t.summary)).size;
  const searches = tools.filter((t) => t.kind === 'search').length;
  if (searches === 0) return `Read ${plural(files, 'file', 'files')}`;
  if (files === 0) return `Searched ${plural(searches, 'time', 'times')}`;
  return `Looked through ${plural(files, 'file', 'files')} and searched ${plural(searches, 'time', 'times')}`;
}

/** What a stretch of work came to, for its folded header: "read 6 files, ran 2 commands". */
export function workSummary(steps: Step[]): string {
  const tools = steps.flatMap((s) => (s.kind === 'explore' ? s.tools : s.kind === 'tool' ? [s.tool] : []));
  const count = (kind: ToolKind) => tools.filter((t) => t.kind === kind);
  const files = (kind: ToolKind) => new Set(count(kind).map((t) => t.summary)).size;

  const parts = [
    files('read') && `read ${plural(files('read'), 'file', 'files')}`,
    count('search').length && `searched ${plural(count('search').length, 'time', 'times')}`,
    count('command').length && `ran ${plural(count('command').length, 'command', 'commands')}`,
    files('write') && `changed ${plural(files('write'), 'file', 'files')}`,
    count('web').length && `went online ${plural(count('web').length, 'time', 'times')}`,
    count('agent').length && `asked ${plural(count('agent').length, 'helper', 'helpers')}`,
    count('other').length && `used ${plural(count('other').length, 'tool', 'tools')}`,
  ].filter((p): p is string => typeof p === 'string');

  if (parts.length === 0) return 'thought it over';
  return parts.length === 1 ? parts[0] : `${parts.slice(0, -1).join(', ')} and ${parts.at(-1)}`;
}

/** "2m 14s", "45s", "1h 3m"; null when either end is unknown. */
export function duration(from: string | null, to: string | null): string | null {
  if (!from || !to) return null;
  const seconds = Math.round((Date.parse(to) - Date.parse(from)) / 1000);
  if (!Number.isFinite(seconds) || seconds < 1) return null;
  if (seconds < 60) return `${seconds}s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes}m ${seconds % 60}s`;
  return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
}

export function shortTime(at: string | null): string | null {
  if (!at) return null;
  const d = new Date(at);
  return Number.isNaN(d.getTime()) ? null : d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
}

function hasStatus(step: Step, status: ToolEntry['status']): boolean {
  if (step.kind === 'explore') return step.tools.some((t) => t.status === status);
  return step.kind === 'tool' && step.tool.status === status;
}

export const isRunning = (step: Step) => hasStatus(step, 'running');

export const hasFailed = (step: Step) => hasStatus(step, 'failed');
