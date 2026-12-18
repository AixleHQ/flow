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
  if (tools === null) return 'Every tool';
  if (tools.length === 0) return 'No tools';
  return tools.length === 1 ? '1 tool' : `${tools.length} tools`;
}

/** Only a remote server on the streamable HTTP transport takes a limit; why another does not. */
export function unlimitableReason(server: LimitableServer): string | null {
  if (server.transport === 'stdio') {
    return `${server.name} runs inside the agent container, next to its credential, so Flow cannot limit its tools. To limit them, host it as a remote MCP server.`;
  }
  if (server.transport === 'sse') {
    return `${server.name} uses the legacy SSE transport. A tool limit needs a server on the streamable HTTP transport.`;
  }
  return null;
}
