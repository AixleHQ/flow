import {
  Alert,
  Badge,
  Button,
  Checkbox,
  Group,
  Loader,
  Modal,
  ScrollArea,
  SegmentedControl,
  Stack,
  TagsInput,
  Text,
  TextInput,
  UnstyledButton,
} from '@mantine/core';
import { IconInfoCircle } from '@tabler/icons-react';
import { useEffect, useMemo, useState, type FC } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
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
  workflow: 'every step of this workflow',
  session: 'this session',
};

const ToolRow: FC<{
  name: string;
  description: string | null;
  checked: boolean;
  refused: boolean;
  disabled: boolean;
  onToggle: (checked: boolean) => void;
}> = ({ name, description, checked, refused, disabled, onToggle }) => {
  const [open, setOpen] = useState(false);

  return (
    <Stack gap={2}>
      <Group gap="xs" wrap="nowrap">
        <Checkbox
          label={name}
          checked={checked}
          disabled={disabled}
          onChange={(event) => onToggle(event.currentTarget.checked)}
          styles={{ label: { fontFamily: 'var(--mantine-font-family-monospace)', fontSize: 13 } }}
        />
        {refused && (
          <Badge size="xs" color="orange" variant="light">
            Refused by the workflow&apos;s limit
          </Badge>
        )}
        {description && (
          <UnstyledButton
            fz={12}
            c="dimmed"
            onClick={() => setOpen((value) => !value)}
            aria-expanded={open}
            aria-label={`Description of ${name}`}
          >
            {open ? 'Hide description' : 'Description'}
          </UnstyledButton>
        )}
      </Group>
      {description && open && (
        <Text fz={12} c="dimmed" pl={30} style={{ whiteSpace: 'pre-wrap' }}>
          {description}
        </Text>
      )}
    </Stack>
  );
};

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
  const shown = known.filter((tool) => tool.name.toLowerCase().includes(query.trim().toLowerCase()));
  const refused = refusedByCeiling(tools, ceiling);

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

  return (
    <Modal opened={opened} onClose={onClose} title={`Tools of ${server.name}`} size="lg">
      {reason ? (
        <Stack gap="md">
          <Text fz={13}>{reason}</Text>
          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
          </Group>
        </Stack>
      ) : (
        <Stack gap="md">
          {ceiling !== null && (
            <Text fz={13} c="dimmed">
              The workflow already limits {server.name} to {ceiling.length === 1 ? '1 tool' : `${ceiling.length} tools`}
              . A step&apos;s limit can only narrow it: a tool the workflow leaves out stays refused.
            </Text>
          )}
          <SegmentedControl
            value={limited ? 'limited' : 'every'}
            onChange={(next) => setLimited(next === 'limited')}
            disabled={readOnly}
            data={[
              { value: 'every', label: 'Every tool' },
              { value: 'limited', label: 'Only the tools chosen' },
            ]}
            aria-label={`Which tools of ${server.name} ${SUBJECT_LABEL[subject]} may call`}
          />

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
                  <TextInput
                    placeholder="Find a tool"
                    aria-label="Find a tool"
                    value={query}
                    onChange={(event) => setQuery(event.currentTarget.value)}
                  />
                  <ScrollArea.Autosize mah={320}>
                    <Stack gap={6}>
                      {shown.map((tool) => (
                        <ToolRow
                          key={tool.name}
                          name={tool.name}
                          description={tool.description}
                          checked={tools.includes(tool.name)}
                          refused={refused.includes(tool.name)}
                          disabled={readOnly}
                          onToggle={(checked) => toggle(tool.name, checked)}
                        />
                      ))}
                    </Stack>
                  </ScrollArea.Autosize>
                  {catalog?.source === 'snapshot' && (
                    <Text fz={12} c="dimmed">
                      These names come from when {server.name} was added. Read the list again for the current tools and
                      their descriptions.
                    </Text>
                  )}
                </>
              ) : (
                <Alert variant="light" color="gray" icon={<IconInfoCircle size={16} />}>
                  Flow does not know the tools of {server.name}. Read its tool list below, type the names as the
                  server&apos;s tools/list gives them, or ask an agent that has the server to fill this limit through
                  your personal MCP.
                </Alert>
              )}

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
              {refused.length > 0 && known.length === 0 && (
                <Text fz={12} c="orange">
                  The workflow&apos;s limit leaves out {refused.join(', ')}:{' '}
                  {refused.length === 1 ? 'it stays' : 'they stay'} refused.
                </Text>
              )}
              {tools.length === 0 && (
                <Text fz={12} c="orange">
                  With no tool chosen, {SUBJECT_LABEL[subject]} gets none of {server.name}&apos;s tools.
                </Text>
              )}

              {projectId !== null && !readOnly && (
                <Stack gap={4}>
                  <Group gap="xs">
                    <Button variant="default" size="compact-sm" onClick={readList} loading={reading}>
                      Read the tool list
                    </Button>
                    <Text fz={12} c="dimmed">
                      Flow asks {server.name} for its tools now, with {credential}, and reads nothing else.
                    </Text>
                  </Group>
                  {readError && (
                    <Text fz={12} c="red">
                      {readError}
                    </Text>
                  )}
                </Stack>
              )}

              {subject !== 'session' && (
                <Alert variant="light" color="blue" icon={<IconInfoCircle size={16} />}>
                  Say in the instructions what the agent does when a call is refused, for example: report the refusal
                  and stop.
                </Alert>
              )}
            </Stack>
          )}

          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Cancel
            </Button>
            {!readOnly && (
              <Button
                onClick={() => {
                  onSave(limited ? tools : null);
                  onClose();
                }}
              >
                Save
              </Button>
            )}
          </Group>
        </Stack>
      )}
    </Modal>
  );
};
