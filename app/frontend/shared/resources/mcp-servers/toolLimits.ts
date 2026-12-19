/**
 * Tool limits on MCP servers, by server id (docs/design/mcp-step-tool-allowlist.md): a
 * server's entry is the only tools a session may call on it, and a server without an
 * entry gets every tool.
 */
export type ToolLimits = Record<string, string[]>;

export interface LimitableServer {
  id: number;
  name: string;
  transport?: string | null;
}

export const limitOf = (limits: ToolLimits | undefined, serverId: number): string[] | null =>
  limits?.[String(serverId)] ?? null;

/** `tools: null` removes the limit: the server gets every tool again. */
export function withLimit(limits: ToolLimits | undefined, serverId: number, tools: string[] | null): ToolLimits {
  const next = { ...(limits ?? {}) };
  if (tools === null) delete next[String(serverId)];
  else next[String(serverId)] = tools;
  return next;
}

/** The limits of the servers still listed: a server taken off the list takes its limit with it. */
export function listedLimits(limits: ToolLimits | undefined, serverIds: number[] | undefined): ToolLimits {
  const listed = new Set((serverIds ?? []).map(String));
  return Object.fromEntries(Object.entries(limits ?? {}).filter(([id]) => listed.has(id)));
}

/** Tools a narrower route's limit names that the wider one leaves out: they stay refused. */
export const refusedByCeiling = (tools: string[], ceiling: string[] | null): string[] =>
  ceiling === null ? [] : tools.filter((tool) => !ceiling.includes(tool));

export function limitSummary(tools: string[] | null): string {
  if (tools === null) return 'All tools';
  if (tools.length === 0) return 'No tools';
  return tools.length === 1 ? '1 tool' : `${tools.length} tools`;
}

/** The first names of a limit, for a row that has no room for all of them. */
export function toolPreview(tools: string[], shown = 2): { names: string[]; more: number } {
  return { names: tools.slice(0, shown), more: Math.max(tools.length - shown, 0) };
}

/** Only a remote server on the streamable HTTP transport takes a limit; why another does not. */
export function unlimitableReason(server: LimitableServer): string | null {
  if (server.transport === 'stdio') {
    return `${server.name} runs inside the agent's container: its calls never pass through Flow, so Flow cannot refuse any. To limit it, host it as a remote MCP server.`;
  }
  if (server.transport === 'sse') {
    return `${server.name} uses the legacy SSE transport. A tool limit needs a server on the streamable HTTP transport.`;
  }
  return null;
}

/** The same, short enough for the server's row. */
export function unlimitableNote(server: LimitableServer): string | null {
  if (server.transport === 'stdio') return "Runs inside the agent's container, so Flow can't limit it";
  if (server.transport === 'sse') return 'Uses the legacy SSE transport, which takes no limit';
  return null;
}

/**
 * A limit on a server that cannot take one, kept from when it was on http: sessions leave
 * such a server out rather than hand it every tool.
 */
export function leftOutNote(server: LimitableServer, fromWorkflow: boolean): string | null {
  let what: string | null = null;
  if (server.transport === 'stdio') what = "a server in the agent's container";
  if (server.transport === 'sse') what = 'a server on the legacy SSE transport';
  if (what === null) return null;
  const limit = fromWorkflow ? "the workflow's limit covers it" : 'it has a tool limit';
  return `Agents don't get this server: ${limit}, and ${what} can't take one`;
}

export function leftOutReason(server: LimitableServer, fromWorkflow: boolean): string | null {
  const reason = unlimitableReason(server);
  if (reason === null) return null;
  const fix = fromWorkflow ? " Remove the limit from the workflow's base resources." : '';
  return `${reason} While it has a limit, agents don't get it.${fix}`;
}
