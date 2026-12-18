import type { ToolEntry } from 'shared/components/SessionShowContent/chatModel';

export const buildToolEntry = (overrides: Partial<ToolEntry> = {}): ToolEntry => ({
  id: 't1',
  type: 'tool',
  kind: 'command',
  name: 'Bash',
  summary: null,
  detail: null,
  diff: null,
  status: 'done',
  output: null,
  at: null,
  ...overrides,
});
