import { Head, router } from '@inertiajs/react';
import {
  Badge,
  Box,
  Button,
  Card,
  Checkbox,
  Code,
  CopyButton,
  Divider,
  Group,
  Stack,
  Text,
  Title,
  UnstyledButton,
} from '@mantine/core';
import { IconCheck, IconChevronRight, IconCopy, IconExternalLink } from '@tabler/icons-react';
import { useEffect, useMemo, useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import {
  disableMCPTokenProfilePath,
  profileMCPAppPath,
  regenerateMCPTokenProfilePath,
  updateMCPToolsProfilePath,
} from 'shared/routes';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { ProfileTabs } from './ProfileTabs';

interface McpTool {
  name: string;
  description: string;
  readOnly: boolean;
}

interface McpToolGroup {
  tag: string;
  title: string;
  blurb: string | null;
  tools: McpTool[];
}

// An app connected through OAuth (MCPAuthGrant), as opposed to the token.
interface McpApp {
  id: number;
  name: string;
  createdAt: string;
  lastUsedAt: string | null;
}

interface McpProps {
  enabled: boolean;
  lastUsedAt: string | null;
  serverUrl: string;
  serverName: string;
  token: string | null;
  toolGroups: McpToolGroup[];
  // null means "every tool, including ones added later" — see
  // Tools::PersonalMCP.update_selection!.
  enabledTools: string[] | null;
  apps: McpApp[];
  /** Aixle's own apps (Aixle Work, the CLI) that use the server; they are signed out on the Security tab. */
  signedInApps?: string[];
}

interface Props {
  mcp: McpProps;
}

const sorted = (names: Iterable<string>) => [...names].sort();
const sameSelection = (a: string[], b: string[]) => a.length === b.length && a.every((n, i) => n === b[i]);

// Cursor installs a server from a deeplink whose `config` is the base64 of the
// server entry alone (no name wrapper) — the same object that would sit under
// the server's key in mcp.json.
const clientConfig = (serverUrl: string, token: string) => ({
  url: serverUrl,
  headers: { Authorization: `Bearer ${token}` },
});

const cursorInstallLink = (serverName: string, serverUrl: string, token: string) => {
  const config = btoa(JSON.stringify(clientConfig(serverUrl, token)));
  return `cursor://anysphere.cursor-deeplink/mcp/install?name=${encodeURIComponent(serverName)}&config=${encodeURIComponent(config)}`;
};

function CopyAction({ value, label }: { value: string; label: string }) {
  return (
    <CopyButton value={value}>
      {({ copied, copy }) => (
        <Button
          variant="subtle"
          size="compact-xs"
          onClick={copy}
          leftSection={copied ? <IconCheck size={12} /> : <IconCopy size={12} />}
        >
          {copied ? 'Copied' : label}
        </Button>
      )}
    </CopyButton>
  );
}

// The token exists in the UI exactly once, right after it is generated: the
// server keeps only a digest. Everything a client needs is therefore built and
// offered here — after a reload the only way back is a new token.
function ConnectionSection({ mcp }: { mcp: McpProps }) {
  const claudeCommand = mcp.token
    ? `claude mcp add ${mcp.serverName} --transport http ${mcp.serverUrl} --header "Authorization: Bearer ${mcp.token}"`
    : null;
  // Codex takes the bearer token only from an environment variable, so the
  // snippet exports it first; the variable must also be set wherever codex runs.
  const codexCommand = mcp.token
    ? `export FLOW_MCP_TOKEN="${mcp.token}"\ncodex mcp add ${mcp.serverName} --url ${mcp.serverUrl} --bearer-token-env-var FLOW_MCP_TOKEN`
    : null;
  const jsonConfig = mcp.token
    ? JSON.stringify({ mcpServers: { [mcp.serverName]: clientConfig(mcp.serverUrl, mcp.token) } }, null, 2)
    : null;

  return (
    <Card p={24}>
      <Title order={4} mb={4}>
        Personal MCP
      </Title>
      <Text fz={14} c="dimmed" mb="md">
        Connect your AI agent (Claude Code, Codex, Cursor, ...) to Aixle Flow: list your projects, manage board tasks
        and build workflows — with exactly your access level.
      </Text>

      <Box mb="md">
        <Group justify="space-between" align="center" wrap="nowrap" gap="sm">
          <Text fz={14} fw={600} c="var(--app-text-primary)">
            Server URL
          </Text>
          <CopyAction value={mcp.serverUrl} label="Copy URL" />
        </Group>
        <Code block my={8} data-testid="mcp-server-url">
          {mcp.serverUrl}
        </Code>
        {/* Apps that sign in (OAuth) need nothing else: they open this Aixle in
            the browser and ask for consent. The token below is for the rest. */}
        <Text fz={13} c="dimmed">
          Apps that sign in — Claude, Claude Desktop and Cowork, ChatGPT, VS Code, Claude Code — need only this URL: add
          it as a custom connector or MCP server, and allow access when Aixle asks. For Claude Code:
        </Text>
        <Code block mt={8} data-testid="mcp-claude-oauth-command">
          {`claude mcp add ${mcp.serverName} --transport http ${mcp.serverUrl}`}
        </Code>
      </Box>

      <Divider my="md" />

      <Title order={5} mb={4}>
        Token
      </Title>
      <Text fz={13} c="dimmed" mb="sm">
        For clients that cannot sign in, or to configure one without a browser.
      </Text>

      <Group gap={8} mb="md">
        <StatusBadge tone={mcp.enabled ? 'success' : 'neutral'}>{mcp.enabled ? 'Enabled' : 'Disabled'}</StatusBadge>
        {mcp.enabled && <StatusBadge tone="neutral">{mcp.lastUsedAt ? 'In use' : 'Not used yet'}</StatusBadge>}
      </Group>

      {mcp.token && (
        <Box mb="md" data-ph-block>
          <Group justify="space-between" align="center" wrap="nowrap" gap="sm">
            <Text fz={14} fw={600} c="var(--app-text-primary)">
              Your token — copy it now, it will not be shown again:
            </Text>
            {/* This is the only moment the token exists in the UI, so it needs a
                copy affordance, not a select-the-text-yourself code block. */}
            <CopyButton value={mcp.token}>
              {({ copied, copy }) => (
                <Button
                  variant={copied ? 'light' : 'filled'}
                  size="compact-sm"
                  onClick={copy}
                  leftSection={copied ? <IconCheck size={14} /> : <IconCopy size={14} />}
                >
                  {copied ? 'Copied' : 'Copy token'}
                </Button>
              )}
            </CopyButton>
          </Group>
          <Code block my={8} data-testid="mcp-token">
            {mcp.token}
          </Code>

          <Group justify="space-between" align="center" wrap="nowrap" gap="sm" mt="md">
            <Text fz={13} c="dimmed">
              Add to Cursor:
            </Text>
            {/* The deeplink carries the token, so it only works while this page
                still holds one — hence the button lives beside the token, not
                on the always-visible part of the page. */}
            <Group gap={4} wrap="nowrap">
              <Button
                component="a"
                href={cursorInstallLink(mcp.serverName, mcp.serverUrl, mcp.token)}
                variant="light"
                size="compact-sm"
                leftSection={<IconExternalLink size={14} />}
              >
                Add to Cursor
              </Button>
              <CopyAction value={jsonConfig ?? ''} label="Copy JSON" />
            </Group>
          </Group>

          <Group justify="space-between" align="center" wrap="nowrap" gap="sm" mt="md">
            <Text fz={13} c="dimmed" mb={4}>
              Add to Claude Code:
            </Text>
            <CopyAction value={claudeCommand ?? ''} label="Copy command" />
          </Group>
          <Code block data-testid="mcp-claude-command">
            {claudeCommand}
          </Code>

          <Group justify="space-between" align="center" wrap="nowrap" gap="sm" mt="md">
            <Text fz={13} c="dimmed" mb={4}>
              Add to Codex (keep <Code>FLOW_MCP_TOKEN</Code> exported in your shell profile):
            </Text>
            <CopyAction value={codexCommand ?? ''} label="Copy command" />
          </Group>
          <Code block data-testid="mcp-codex-command">
            {codexCommand}
          </Code>
        </Box>
      )}

      {mcp.enabled && !mcp.token && (
        <Text fz={13} c="dimmed" mb="md">
          MCP access is enabled.
          {mcp.lastUsedAt ? ` Last used ${new Date(mcp.lastUsedAt).toLocaleString()}.` : ' Not used yet.'}
        </Text>
      )}

      <Group gap="sm">
        <Button
          variant={mcp.enabled ? 'default' : 'filled'}
          onClick={() => router.post(regenerateMCPTokenProfilePath(), {}, { preserveScroll: true })}
        >
          {mcp.enabled ? 'Regenerate token' : 'Create token'}
        </Button>
      </Group>
    </Card>
  );
}

function AppsSection({ mcp }: { mcp: McpProps }) {
  const signedInApps = mcp.signedInApps ?? [];
  const anyAccess = mcp.enabled || mcp.apps.length > 0 || signedInApps.length > 0;

  return (
    <Card p={24} mt={16}>
      <Title order={4} mb={4}>
        Connected apps
      </Title>
      <Text fz={14} c="dimmed" mb="md">
        Apps you allowed to sign in to this server. Each one acts as you until you disconnect it.
      </Text>

      {mcp.apps.length === 0 ? (
        <Text fz={13} c="dimmed">
          No apps connected yet.
        </Text>
      ) : (
        <Stack gap="xs">
          {mcp.apps.map((app) => (
            <Card key={app.id} withBorder p="sm">
              <Group justify="space-between" wrap="nowrap" gap="sm">
                <Box>
                  <Text fz={14} fw={600}>
                    {app.name}
                  </Text>
                  <Text fz={12} c="dimmed">
                    Connected {new Date(app.createdAt).toLocaleString()}
                    {app.lastUsedAt ? ` · last used ${new Date(app.lastUsedAt).toLocaleString()}` : ' · not used yet'}
                  </Text>
                </Box>
                <Button
                  variant="subtle"
                  color="red"
                  size="compact-sm"
                  aria-label={`Disconnect ${app.name}`}
                  onClick={() => router.delete(profileMCPAppPath(app.id), { preserveScroll: true })}
                >
                  Disconnect
                </Button>
              </Group>
            </Card>
          ))}
        </Stack>
      )}

      {signedInApps.length > 0 && (
        <Text fz={13} c="dimmed" mt="md">
          {signedInApps.join(', ')} {signedInApps.length === 1 ? 'uses' : 'use'} this server too. Disabling MCP access
          takes it away from {signedInApps.length === 1 ? 'it' : 'them'} and keeps{' '}
          {signedInApps.length === 1 ? 'it' : 'them'} signed in; sign out an app under Security.
        </Text>
      )}

      {/* One switch for every way in: the token and every connected app. */}
      {anyAccess && (
        <Group mt="md">
          <Button
            variant="subtle"
            color="red"
            onClick={() => router.delete(disableMCPTokenProfilePath(), { preserveScroll: true })}
          >
            Disable all MCP access
          </Button>
        </Group>
      )}
    </Card>
  );
}

function ToolsSection({ mcp }: { mcp: McpProps }) {
  const allNames = useMemo(() => mcp.toolGroups.flatMap((g) => g.tools.map((t) => t.name)), [mcp.toolGroups]);
  const [selected, setSelected] = useState<Set<string>>(() => new Set(mcp.enabledTools ?? allNames));
  const [baseline, setBaseline] = useState<string[]>(() => sorted(mcp.enabledTools ?? allNames));
  const [saving, setSaving] = useState(false);
  const [expanded, setExpanded] = useState<Set<string>>(new Set());

  const dirty = !sameSelection(sorted(selected), baseline);

  const toggleGroup = (tag: string) =>
    setExpanded((prev) => {
      const next = new Set(prev);
      if (!next.delete(tag)) next.add(tag);
      return next;
    });

  const setNames = (names: string[], on: boolean) =>
    setSelected((prev) => {
      const next = new Set(prev);
      names.forEach((n) => (on ? next.add(n) : next.delete(n)));
      return next;
    });

  const save = () =>
    new Promise<boolean>((resolve) => {
      setSaving(true);
      // Sending every name is how "all" is expressed: the server stores that as
      // NULL, which keeps tools added in a later release switched on.
      router.patch(
        updateMCPToolsProfilePath(),
        { toolNames: [...selected] },
        {
          preserveScroll: true,
          onSuccess: () => {
            setBaseline(sorted(selected));
            resolve(true);
          },
          onFinish: () => {
            setSaving(false);
            resolve(false);
          },
        },
      );
    });

  useUnsavedChanges({ dirty, saving, onSave: save });

  return (
    <Card p={24} mt={16}>
      <Group justify="space-between" align="flex-start" wrap="nowrap" gap="sm">
        <Box>
          <Title order={4} mb={4}>
            Tools
          </Title>
          <Text fz={14} c="dimmed">
            Which tools this server offers your agent. Switching the ones you never use off keeps them out of the
            agent&apos;s context — it is not a permission boundary: the token and every connected app always run as you,
            with your access level.
          </Text>
        </Box>
        <Badge variant="light" size="lg" style={{ flexShrink: 0 }}>
          {selected.size} / {allNames.length}
        </Badge>
      </Group>

      <Group gap="xs" mt="md">
        <Button variant="default" size="compact-xs" onClick={() => setNames(allNames, true)}>
          Select all
        </Button>
        <Button variant="default" size="compact-xs" onClick={() => setNames(allNames, false)}>
          Clear
        </Button>
      </Group>

      <Divider my="md" />

      {/* Groups start collapsed and their rows are only mounted while open —
          the real registry is ~85 tools, and rendering every checkbox at once
          turns this card into most of the page. */}
      <Stack gap="xs">
        {mcp.toolGroups.map((group) => {
          const names = group.tools.map((t) => t.name);
          const on = names.filter((n) => selected.has(n)).length;
          const isOpen = expanded.has(group.tag);

          return (
            <Card key={group.tag} withBorder p={0}>
              <UnstyledButton onClick={() => toggleGroup(group.tag)} aria-expanded={isOpen} w="100%" px="md" py="sm">
                <Group justify="space-between" wrap="nowrap" gap="sm">
                  <Group gap={8} wrap="nowrap">
                    <IconChevronRight
                      size={14}
                      style={{ transform: isOpen ? 'rotate(90deg)' : undefined, flexShrink: 0 }}
                    />
                    <Text fw={600} fz={14}>
                      {group.title}
                    </Text>
                  </Group>
                  <Text fz={12} c="dimmed">
                    {on} / {names.length}
                  </Text>
                </Group>
              </UnstyledButton>

              {isOpen && (
                <Box px="md" pb="md">
                  {group.blurb && (
                    <Text fz={12} c="dimmed" mb="sm">
                      {group.blurb}
                    </Text>
                  )}
                  <Group gap="xs" mb="sm">
                    <Button variant="subtle" size="compact-xs" onClick={() => setNames(names, true)}>
                      All
                    </Button>
                    <Button variant="subtle" size="compact-xs" onClick={() => setNames(names, false)}>
                      None
                    </Button>
                  </Group>
                  <Stack gap="xs">
                    {group.tools.map((tool) => (
                      <Checkbox
                        key={tool.name}
                        label={tool.name}
                        // Appended to the description rather than badged next to
                        // the label: the label is the checkbox's accessible name,
                        // and it should stay exactly the tool the agent calls.
                        description={tool.readOnly ? tool.description : `${tool.description} · writes`}
                        checked={selected.has(tool.name)}
                        onChange={(e) => setNames([tool.name], e.currentTarget.checked)}
                      />
                    ))}
                  </Stack>
                </Box>
              )}
            </Card>
          );
        })}
      </Stack>

      <Group mt="md" gap="sm">
        <Button onClick={() => void save()} disabled={!dirty || saving} loading={saving}>
          Save tools
        </Button>
        {dirty && (
          <Text fz={12} c="dimmed">
            Unsaved changes. A connected client picks them up on its next connection.
          </Text>
        )}
      </Group>
    </Card>
  );
}

function ProfileMcpPage({ mcp: props }: Props) {
  // The token is shown from this component's own state and taken out of the page
  // props at once, so the history entry Back returns to no longer carries it.
  // Enable and Regenerate are router.post visits, which Inertia answers without
  // remounting the page, so a token arriving later has to be taken into state too.
  const [token, setToken] = useState(props.token);
  useEffect(() => {
    if (!props.token) return;
    setToken(props.token);
    router.replaceProp('mcp.token', null);
  }, [props.token]);
  useEffect(() => {
    if (!props.enabled) setToken(null);
  }, [props.enabled]);
  const mcp = { ...props, token };

  return (
    <AuthLayout>
      <Head title="Personal MCP" />
      <Box maw={1120} mx="auto">
        <Title order={1} fz={28} fw={600} c="var(--app-text-primary)" mb={4}>
          My Profile
        </Title>
        {/* Unlike the account tab, none of this is per company: the token and every
            connected app are the user, and reach every company they belong to. */}
        <Text size="sm" c="dimmed" mb={24}>
          Your personal MCP server works across every company you belong to.
        </Text>

        <ProfileTabs active="mcp" />

        <ConnectionSection mcp={mcp} />
        <AppsSection mcp={mcp} />
        <ToolsSection mcp={mcp} />
      </Box>
    </AuthLayout>
  );
}

export default ProfileMcpPage;
