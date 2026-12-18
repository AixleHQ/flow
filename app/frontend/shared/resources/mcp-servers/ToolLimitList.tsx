import { ActionIcon, Group, Stack, Text, Tooltip } from '@mantine/core';
import { IconAdjustmentsHorizontal } from '@tabler/icons-react';
import { useState, type FC } from 'react';

import { ToolLimitModal, type ToolLimitSubject } from './ToolLimitModal';
import {
  type LimitableServer,
  limitOf,
  limitSummary,
  refusedByCeiling,
  type ToolLimits,
  unlimitableReason,
  withLimit,
} from './toolLimits';

interface ToolLimitListProps {
  projectId: number | null;
  /** The servers on the list, in its order. */
  servers: LimitableServer[];
  limits: ToolLimits | undefined;
  onChange: (limits: ToolLimits) => void;
  subject: ToolLimitSubject;
  /** The workflow's limits, which a step's can only narrow. */
  ceiling?: ToolLimits;
  readOnly?: boolean;
}

/**
 * One row per chosen MCP server: which of its tools the session may call, and a button that
 * opens the limit (docs/design/mcp-step-tool-allowlist.md §4.1).
 */
export const ToolLimitList: FC<ToolLimitListProps> = ({
  projectId,
  servers,
  limits,
  onChange,
  subject,
  ceiling,
  readOnly = false,
}) => {
  const [editing, setEditing] = useState<LimitableServer | null>(null);
  if (servers.length === 0) return null;

  return (
    <Stack gap={2} mt={6} aria-label="Tool limits">
      {servers.map((server) => {
        const tools = limitOf(limits, server.id);
        const workflowLimit = limitOf(ceiling, server.id);
        const refused = tools ? refusedByCeiling(tools, workflowLimit) : [];
        const reason = unlimitableReason(server);
        const summary = reason
          ? 'Every tool: no limit on this transport'
          : tools === null && workflowLimit !== null
            ? `Workflow's limit: ${limitSummary(workflowLimit).toLowerCase()}`
            : limitSummary(tools);

        return (
          <Group key={server.id} gap="xs" wrap="nowrap" justify="space-between">
            <Text fz={12} truncate>
              {server.name}
              <Text span fz={12} c={tools === null ? 'dimmed' : undefined} fw={tools === null ? undefined : 600}>
                {' — '}
                {summary}
              </Text>
              {refused.length > 0 && (
                <Text span fz={12} c="orange">
                  {` (${refused.length} refused by the workflow's limit)`}
                </Text>
              )}
            </Text>
            <Tooltip label={reason ?? 'Choose which tools may be called'} withArrow multiline maw={280}>
              <ActionIcon
                variant="subtle"
                size="sm"
                onClick={() => setEditing(server)}
                aria-label={`Tool limit for ${server.name}`}
              >
                <IconAdjustmentsHorizontal size={14} />
              </ActionIcon>
            </Tooltip>
          </Group>
        );
      })}
      {editing && (
        <ToolLimitModal
          opened
          onClose={() => setEditing(null)}
          projectId={projectId}
          server={editing}
          value={limitOf(limits, editing.id)}
          onSave={(tools) => onChange(withLimit(limits, editing.id, tools))}
          subject={subject}
          ceiling={limitOf(ceiling, editing.id)}
          readOnly={readOnly}
        />
      )}
    </Stack>
  );
};
