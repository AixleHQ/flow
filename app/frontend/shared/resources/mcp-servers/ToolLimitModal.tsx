import {
  ActionIcon,
  Badge,
  Box,
  Button,
  Checkbox,
  Group,
  Loader,
  Modal,
  Radio,
  SegmentedControl,
  SimpleGrid,
  Stack,
  TagsInput,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import { IconListSearch, IconLock, IconPlus, IconRefresh, IconSearch } from '@tabler/icons-react';
import { useEffect, useMemo, useState, type FC, type ReactNode } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { formatUiDayTime } from 'shared/lib/formatDate';
import { apiV1ProjectMCPServerToolCatalogPath } from 'shared/routes';

import { type LimitableServer, refusedByCeiling, unlimitableReason } from './toolLimits';

export interface ToolCatalog {
  tools: { name: string; description: string | null }[];
  source: 'catalog' | 'snapshot' | 'none';
  fetchedAt: string | null;
  limitable: boolean;
  transport: string;
  oauth: boolean;
  credentialScope: string;
}

/** Who the limit holds: a workflow step, every step of a workflow, or an interactive session. */
export type ToolLimitSubject = 'step' | 'workflow' | 'session';

/** Mount it when it opens: it starts from `value` and keeps its own edits until Save. */
interface ToolLimitModalProps {
  opened: boolean;
  onClose: () => void;
  /** Null outside a project: the picker then offers manual entry only. */
  projectId: number | null;
  server: LimitableServer;
  value: string[] | null;
  onSave: (tools: string[] | null) => void;
  subject: ToolLimitSubject;
  /** The workflow's own limit on this server, which a step's limit can only narrow. */
  ceiling?: string[] | null;
  readOnly?: boolean;
}

const SUBJECT_LABEL: Record<ToolLimitSubject, string> = {
  step: 'this step',
  workflow: 'this workflow',
  session: 'this session',
};

const INSTRUCTIONS_TIP: Record<ToolLimitSubject, string | null> = {
  step: "Tell the agent in the step's instructions what to do when a call is refused, for example: report it and stop.",
  workflow:
    "Tell the agent in the steps' instructions what to do when a call is refused, for example: report it and stop.",
  session: null,
};

const countTools = (count: number) => (count === 1 ? '1 tool' : `${count} tools`);

const ModeCard: FC<{ value: string; title: string; description: string; checked: boolean; disabled: boolean }> = ({
  value,
  title,
  description,
  checked,
  disabled,
}) => (
  <Radio.Card
    value={value}
    radius="md"
    p="sm"
    disabled={disabled}
    aria-label={title}
    style={{
      borderColor: checked ? 'var(--app-primary)' : 'var(--app-border-default)',
      background: checked ? 'var(--app-action-selected)' : undefined,
    }}
  >
    <Group wrap="nowrap" align="flex-start" gap="sm">
      <Radio.Indicator mt={2} />
      <Stack gap={2}>
        <Text fz={13} fw={500}>
          {title}
        </Text>
        <Text fz={12} c="var(--app-text-secondary)">
          {description}
        </Text>
      </Stack>
    </Group>
  </Radio.Card>
);

const ToolRow: FC<{
  name: string;
  description: string | null;
  checked: boolean;
  refused: boolean;
  disabled: boolean;
  first: boolean;
  onToggle: (checked: boolean) => void;
}> = ({ name, description, checked, refused, disabled, first, onToggle }) => (
  <Group
    gap="sm"
    wrap="nowrap"
    align="flex-start"
    px={14}
    py={10}
    title={description ?? undefined}
    style={{
      borderTop: first ? undefined : '1px solid var(--app-border-subtle)',
      background: refused ? 'var(--app-warning-bg)' : undefined,
    }}
  >
    <Checkbox
      label={name}
      description={description}
      checked={checked}
      disabled={disabled}
      onChange={(event) => onToggle(event.currentTarget.checked)}
      style={{ flex: 1, minWidth: 0 }}
      styles={{
        body: { minWidth: 0 },
        labelWrapper: { minWidth: 0, flex: 1, overflow: 'hidden' },
        label: { fontFamily: 'var(--mantine-font-family-monospace)', fontSize: 13 },
        description: { fontSize: 12, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' },
      }}
    />
    {refused && (
      <Badge size="sm" radius="xl" tt="none" variant="outline" color="yellow" style={{ flexShrink: 0 }}>
        Outside the workflow&apos;s limit · stays refused
      </Badge>
    )}
  </Group>
);

const Notice: FC<{ children: ReactNode }> = ({ children }) => (
  <Group
    gap={8}
    wrap="nowrap"
    px={12}
    py={8}
    style={{ borderRadius: 8, background: 'var(--app-bg-elevated)', color: 'var(--app-text-secondary)' }}
  >
    <IconLock size={14} style={{ flexShrink: 0 }} />
    <Text fz={12}>{children}</Text>
  </Group>
);

export const ToolLimitModal: FC<ToolLimitModalProps> = ({
  opened,
  onClose,
  projectId,
  server,
  value,
  onSave,
  subject,
  ceiling = null,
  readOnly = false,
}) => {
  const [limited, setLimited] = useState(value !== null);
  const [tools, setTools] = useState<string[]>(value ?? []);
  const [query, setQuery] = useState('');
  const [show, setShow] = useState<'all' | 'picked'>('all');
  const [typing, setTyping] = useState(false);
  const [catalog, setCatalog] = useState<ToolCatalog | null>(null);
  const [loading, setLoading] = useState(false);
  const [reading, setReading] = useState(false);
  const [readError, setReadError] = useState<string | null>(null);
  const reason = unlimitableReason(server);
  const serverId = server.id;

  useEffect(() => {
    if (!opened || projectId === null || reason) return;
    let cancelled = false;
    setLoading(true);
    apiRequest<ToolCatalog>(apiV1ProjectMCPServerToolCatalogPath(projectId, serverId))
      .then((answer) => !cancelled && setCatalog(answer))
      .catch(() => !cancelled && setCatalog(null))
      .finally(() => !cancelled && setLoading(false));
    return () => {
      cancelled = true;
    };
  }, [opened, projectId, serverId, reason]);

  const known = useMemo(() => catalog?.tools ?? [], [catalog]);
  const knownNames = useMemo(() => new Set(known.map((tool) => tool.name)), [known]);
  const others = tools.filter((tool) => !knownNames.has(tool));
  const pickedKnown = tools.length - others.length;
  const needle = query.trim().toLowerCase();
  const shown = known.filter(
    (tool) => tool.name.toLowerCase().includes(needle) && (show === 'all' || tools.includes(tool.name)),
  );
  const refused = refusedByCeiling(tools, ceiling);
  const canRead = projectId !== null && !readOnly;
  const showNames = known.length === 0 ? typing || tools.length > 0 : typing || others.length > 0;
  const tip = INSTRUCTIONS_TIP[subject];

  const readList = async () => {
    if (projectId === null) return;
    setReading(true);
    setReadError(null);
    try {
      setCatalog(
        await apiRequest<ToolCatalog>(apiV1ProjectMCPServerToolCatalogPath(projectId, server.id), { method: 'POST' }),
      );
    } catch (error) {
      setReadError(error instanceof ApiError ? error.message : 'The tool list could not be read');
    } finally {
      setReading(false);
    }
  };

  const toggle = (name: string, checked: boolean) =>
    setTools((current) => (checked ? [...current, name] : current.filter((tool) => tool !== name)));

  const credential = catalog?.oauth
    ? catalog.credentialScope === 'per_user'
      ? `your own connection to ${server.name}`
      : `the project's connection to ${server.name}`
    : `the settings Flow has for ${server.name}`;

  if (reason) {
    return (
      <Modal opened={opened} onClose={onClose} title={`${server.name} tools for ${SUBJECT_LABEL[subject]}`} size="md">
        <Stack gap="md">
          <Text fz={13}>{reason}</Text>
          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
          </Group>
        </Stack>
      </Modal>
    );
  }

  return (
    <Modal
      opened={opened}
      onClose={onClose}
      title={`${server.name} tools for ${SUBJECT_LABEL[subject]}`}
      size={640}
      closeButtonProps={{ 'aria-label': 'Close' }}
      styles={{ title: { fontSize: 17, fontWeight: 600 } }}
    >
      <Stack gap="md">
        <Text fz={13} c="var(--app-text-secondary)">
          Flow refuses any call to a tool you leave out.
        </Text>

        <Radio.Group
          value={limited ? 'limited' : 'every'}
          onChange={(next) => setLimited(next === 'limited')}
          aria-label={`Which tools of ${server.name} ${SUBJECT_LABEL[subject]} may call`}
        >
          <SimpleGrid cols={2} spacing="sm">
            <ModeCard
              value="every"
              title="All tools"
              description={`Everything ${server.name} offers, now and later`}
              checked={!limited}
              disabled={readOnly}
            />
            <ModeCard
              value="limited"
              title="Only the tools I pick"
              description={
                known.length > 0 ? `${pickedKnown} of ${known.length} picked` : `${countTools(tools.length)} picked`
              }
              checked={limited}
              disabled={readOnly}
            />
          </SimpleGrid>
        </Radio.Group>

        {ceiling !== null && (
          <Notice>
            The workflow allows {countTools(ceiling.length)} of {server.name}. A step can only narrow that: a tool the
            workflow leaves out stays refused.
          </Notice>
        )}

        {limited && (
          <Stack gap="sm">
            {loading ? (
              <Group gap="xs">
                <Loader size="xs" />
                <Text fz={13} c="dimmed">
                  Loading the tool list…
                </Text>
              </Group>
            ) : known.length > 0 ? (
              <>
                <Group gap="xs" wrap="nowrap">
                  <TextInput
                    style={{ flex: 1 }}
                    leftSection={<IconSearch size={14} />}
                    placeholder={`Search ${countTools(known.length)}`}
                    aria-label="Search tools"
                    value={query}
                    onChange={(event) => setQuery(event.currentTarget.value)}
                  />
                  <SegmentedControl
                    value={show}
                    onChange={(next) => setShow(next as 'all' | 'picked')}
                    data={[
                      { value: 'all', label: `All ${known.length}` },
                      { value: 'picked', label: `Picked ${pickedKnown}` },
                    ]}
                    aria-label="Show"
                  />
                  {canRead && (
                    <Tooltip
                      label={
                        catalog?.fetchedAt
                          ? `Read the list again (last read ${formatUiDayTime(catalog.fetchedAt)})`
                          : 'Read the list again'
                      }
                      withArrow
                    >
                      <ActionIcon
                        variant="default"
                        size={36}
                        onClick={readList}
                        loading={reading}
                        aria-label="Read the tool list again"
                      >
                        <IconRefresh size={16} />
                      </ActionIcon>
                    </Tooltip>
                  )}
                </Group>
                <Box style={{ border: '1px solid var(--app-border-default)', borderRadius: 10, overflow: 'hidden' }}>
                  <Box style={{ maxHeight: 300, overflowY: 'auto' }}>
                    {shown.length > 0 ? (
                      shown.map((tool, index) => (
                        <ToolRow
                          key={tool.name}
                          name={tool.name}
                          description={tool.description}
                          checked={tools.includes(tool.name)}
                          refused={refused.includes(tool.name)}
                          disabled={readOnly}
                          first={index === 0}
                          onToggle={(checked) => toggle(tool.name, checked)}
                        />
                      ))
                    ) : (
                      <Text fz={13} c="dimmed" px={14} py={12}>
                        {show === 'picked' && !needle ? 'No tool picked yet.' : 'No tool matches.'}
                      </Text>
                    )}
                  </Box>
                </Box>
                {catalog?.source === 'snapshot' && (
                  <Text fz={12} c="dimmed">
                    These names come from when {server.name} was added. Read the list again for its current tools and
                    their descriptions.
                  </Text>
                )}
              </>
            ) : (
              <Stack
                gap={8}
                align="center"
                px="md"
                py="lg"
                style={{ border: '1px dashed var(--app-border-strong)', borderRadius: 10, textAlign: 'center' }}
              >
                <IconListSearch size={26} color="var(--app-text-secondary)" />
                <Text fz={13} fw={500}>
                  Flow doesn&apos;t know {server.name}&apos;s tools yet
                </Text>
                <Text fz={12} c="var(--app-text-secondary)" maw={420}>
                  {canRead
                    ? `Read the list with ${credential}. Flow reads tool names and descriptions only.`
                    : 'Type the names as the server gives them.'}{' '}
                  An agent that has the server can also fill this limit through your personal MCP.
                </Text>
                {canRead && (
                  <Button mt={4} onClick={readList} loading={reading}>
                    Read the tool list
                  </Button>
                )}
                {!showNames && !readOnly && (
                  <Button variant="subtle" size="compact-sm" onClick={() => setTyping(true)}>
                    Type tool names instead
                  </Button>
                )}
              </Stack>
            )}

            {readError && (
              <Text fz={12} c="red">
                {readError}
              </Text>
            )}

            {showNames && (
              <TagsInput
                label={known.length > 0 ? 'Other tool names' : 'Tool names'}
                description="Exact names, as the server gives them (search_issues, not mcp__server__search_issues)."
                value={known.length > 0 ? others : tools}
                onChange={(names) =>
                  setTools(known.length > 0 ? [...tools.filter((tool) => knownNames.has(tool)), ...names] : names)
                }
                disabled={readOnly}
                clearable
              />
            )}
            {refused.length > 0 && known.length === 0 && (
              <Text fz={12} c="var(--app-warning-fg)">
                The workflow&apos;s limit leaves out {refused.join(', ')}:{' '}
                {refused.length === 1 ? 'it stays' : 'they stay'} refused.
              </Text>
            )}
            {tools.length === 0 && !loading && (
              <Text fz={12} c="var(--app-warning-fg)">
                With no tool picked, {SUBJECT_LABEL[subject]} gets none of {server.name}&apos;s tools.
              </Text>
            )}
            {tip && (
              <Text fz={12} c="var(--app-text-secondary)">
                {tip}
              </Text>
            )}
          </Stack>
        )}

        <Group gap="xs" pt="md" justify="flex-end" style={{ borderTop: '1px solid var(--app-border-default)' }}>
          {limited && known.length > 0 && !showNames && !readOnly && (
            <Button
              variant="subtle"
              size="compact-sm"
              leftSection={<IconPlus size={14} />}
              onClick={() => setTyping(true)}
              mr="auto"
            >
              Add a tool by name
            </Button>
          )}
          <Button variant="default" onClick={onClose}>
            {readOnly ? 'Close' : 'Cancel'}
          </Button>
          {!readOnly && (
            <Button
              onClick={() => {
                onSave(limited ? tools : null);
                onClose();
              }}
            >
              Save limit
            </Button>
          )}
        </Group>
      </Stack>
    </Modal>
  );
};
