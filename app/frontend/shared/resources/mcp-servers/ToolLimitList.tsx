import { ActionIcon, Badge, Box, Button, Group, Stack, Text, Tooltip } from '@mantine/core';
import { IconInfoCircle, IconLock } from '@tabler/icons-react';
import { useState, type FC, type ReactNode } from 'react';

import { ToolLimitModal, type ToolLimitSubject } from './ToolLimitModal';
import {
  type LimitableServer,
  limitOf,
  limitSummary,
  refusedByCeiling,
  type ToolLimits,
  toolPreview,
  unlimitableNote,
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

const ToolNames: FC<{ tools: string[] }> = ({ tools }) => {
  const { names, more } = toolPreview(tools);
  return (
    <>
      {names.map((name, index) => (
        <span key={name}>
          {index > 0 && ', '}
          <Text span ff="monospace" fz={12}>
            {name}
          </Text>
        </span>
      ))}
      {more > 0 && ` +${more}`}
    </>
  );
};

const pillProps = { size: 'md', radius: 'xl', tt: 'none', fw: 500, fz: 12, style: { flexShrink: 0 } } as const;

interface RowProps {
  server: LimitableServer;
  tools: string[] | null;
  workflowLimit: string[] | null;
  readOnly: boolean;
  onOpen: () => void;
}

const ServerRow: FC<RowProps> = ({ server, tools, workflowLimit, readOnly, onOpen }) => {
  const note = unlimitableNote(server);
  const refused = tools ? refusedByCeiling(tools, workflowLimit) : [];

  let meta: ReactNode;
  let pill: ReactNode;
  if (note) {
    meta = note;
    pill = (
      <Badge {...pillProps} variant="outline" color="gray" style={{ flexShrink: 0, borderStyle: 'dashed' }}>
        All tools · can&apos;t limit
      </Badge>
    );
  } else if (tools !== null) {
    meta = tools.length === 0 ? 'Every call to it is refused' : <ToolNames tools={tools} />;
    pill = (
      <Badge {...pillProps} variant="light" color="brand" leftSection={<IconLock size={12} />}>
        {limitSummary(tools)}
      </Badge>
    );
  } else if (workflowLimit !== null) {
    meta =
      workflowLimit.length === 0 ? (
        "The workflow's limit refuses every call"
      ) : (
        <>
          The workflow&apos;s limit: <ToolNames tools={workflowLimit} />
        </>
      );
    pill = (
      <Badge {...pillProps} variant="light" color="gray" leftSection={<IconLock size={12} />}>
        {limitSummary(workflowLimit)} · workflow
      </Badge>
    );
  } else {
    meta = 'Can call every tool';
    pill = (
      <Badge {...pillProps} variant="default">
        All tools
      </Badge>
    );
  }

  let action: ReactNode = null;
  if (note) {
    action = (
      <Tooltip
        label={unlimitableReason(server)}
        withArrow
        multiline
        w={300}
        events={{ hover: true, focus: true, touch: true }}
      >
        <ActionIcon variant="default" size={30} aria-label={`Why ${server.name} can't be limited`}>
          <IconInfoCircle size={16} />
        </ActionIcon>
      </Tooltip>
    );
  } else if (readOnly) {
    if (tools !== null) {
      action = (
        <Button
          size="compact-sm"
          variant="default"
          onClick={onOpen}
          aria-label={`View the tool limit of ${server.name}`}
        >
          View
        </Button>
      );
    }
  } else {
    action = (
      <Button
        size="compact-sm"
        variant="default"
        onClick={onOpen}
        aria-label={tools === null ? `Limit the tools of ${server.name}` : `Edit the tool limit of ${server.name}`}
      >
        {tools === null ? 'Limit' : 'Edit'}
      </Button>
    );
  }

  return (
    <Group
      gap="sm"
      wrap="nowrap"
      px={14}
      py={10}
      role="listitem"
      aria-label={server.name}
      style={{ borderTop: '1px solid var(--app-border-default)' }}
    >
      <Stack gap={2} style={{ flex: 1, minWidth: 0 }}>
        <Text fz={13} fw={500} truncate>
          {server.name}
        </Text>
        <Text fz={12} c="var(--app-text-secondary)" truncate>
          {meta}
        </Text>
        {refused.length > 0 && (
          <Text fz={12} c="var(--app-warning-fg)">
            {refused.length === 1
              ? "1 tool is outside the workflow's limit"
              : `${refused.length} tools are outside the workflow's limit`}
          </Text>
        )}
      </Stack>
      {pill}
      {action}
    </Group>
  );
};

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
    <>
      <Box
        role="list"
        aria-label="Tool limits"
        style={{ marginTop: 8, border: '1px solid var(--app-border-default)', borderRadius: 10, overflow: 'hidden' }}
      >
        <Box style={{ marginTop: -1 }}>
          {servers.map((server) => (
            <ServerRow
              key={server.id}
              server={server}
              tools={limitOf(limits, server.id)}
              workflowLimit={limitOf(ceiling, server.id)}
              readOnly={readOnly}
              onOpen={() => setEditing(server)}
            />
          ))}
        </Box>
      </Box>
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
    </>
  );
};
