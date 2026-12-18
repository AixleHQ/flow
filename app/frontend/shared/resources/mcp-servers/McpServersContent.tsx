import {
  ActionIcon,
  Alert,
  Box,
  Button,
  Group,
  SegmentedControl,
  Table,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import {
  IconAlertTriangle,
  IconArchive,
  IconEdit,
  IconPhoto,
  IconPlug,
  IconPlugConnected,
  IconPlus,
  IconSearch,
} from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import type { Connector, MCPServer } from '@/types/generated';

import { ArchivedList } from 'shared/components/versions/ArchivedList';
import { ArchiveSwitch, type ArchiveView } from 'shared/components/versions/ArchiveSwitch';
import { HistoryButton } from 'shared/components/versions/HistoryButton';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { postNavigate } from 'shared/lib/postNavigate';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceCount, ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge, type StatusTone } from 'shared/ui/StatusBadge';

import { ConnectorCatalogModal } from '../connectors/ConnectorCatalogModal';

import { ConnectorUpdateModal } from './ConnectorUpdateModal';
import { ConnectServerModal } from './ConnectServerModal';
import { DeleteMcpServerModal } from './DeleteMcpServerModal';
import { McpServerFormModal } from './McpServerFormModal';
import { driftedServers } from './serverHealth';
import { ServerHealthIcons } from './ServerHealthIcons';
import { ToolDriftModal } from './ToolDriftModal';

// Maps a server's per-user oauth_status to a connection badge (functional labels,
// not colour alone, so the state reads without relying on hue).
const OAUTH_STATUS_BADGE: Record<string, { tone: StatusTone; label: string }> = {
  active: { tone: 'success', label: 'Connected' },
  expiring: { tone: 'warning', label: 'Expiring' },
  pending: { tone: 'neutral', label: 'Not connected' },
  error: { tone: 'danger', label: 'Connection failed' },
};

interface McpServersContentProps {
  mcpServers: MCPServer[];
  archivedMcpServers?: MCPServer[];
  projectId: number;
  configItemNames: string[];
  basePath: string;
  title: string;
  subtitle: string;
  /**
   * Public connector catalog, when this screen offers it. A connector installs
   * as an ordinary MCP server — the catalog is a second way to fill in the same
   * form, not a separate kind of thing — so it lives here rather than in its own
   * section. Omitted on screens that do not offer one.
   */
  connectors?: Connector[];
  connectorQuery?: string;
  connectorsPath?: string;
  catalogSyncedAt?: string | null;
}

// Connectors are project-scoped; the only other kind is a system connector the
// platform provides, which nobody edits. There is no company scope to consider —
// MCPServer refuses any scope but Project.
function canEditServer(server: MCPServer): boolean {
  return server.kind === 'custom';
}

function readOnlyLabel(server: MCPServer): string {
  return server.internal ? 'System' : 'Read-only';
}

export function McpServersContent({
  mcpServers,
  archivedMcpServers = [],
  projectId,
  configItemNames,
  basePath,
  title,
  subtitle,
  connectors,
  connectorQuery = '',
  connectorsPath,
  catalogSyncedAt = null,
}: McpServersContentProps) {
  const { canExecute } = useProjectPermissions();
  const [view, setView] = useState<ArchiveView>('active');
  const [search, setSearch] = useState('');
  // Defaults to 'all'. It used to default to 'custom', which silently hid every
  // system server on first paint — the list looked empty when it was not.
  const [kindFilter, setKindFilter] = useState('all');
  const [formModalOpen, setFormModalOpen] = useState(false);
  const [editServer, setEditServer] = useState<MCPServer | null>(null);
  const [deleteServer, setDeleteServer] = useState<MCPServer | null>(null);
  const [catalogOpen, setCatalogOpen] = useState(false);
  const [driftServer, setDriftServer] = useState<MCPServer | null>(null);
  // Connecting leaves the app entirely, but not immediately: the server runs
  // OAuth discovery (protected-resource metadata → authorization-server metadata
  // → client registration) before it can redirect. That is seconds of a page
  // that looks like it ignored the click. The state is never cleared on purpose
  // — the browser navigating away is what ends it.
  const [connectingId, setConnectingId] = useState<number | null>(null);
  const [connectAsk, setConnectAsk] = useState<MCPServer | null>(null);
  const [updateServer, setUpdateServer] = useState<MCPServer | null>(null);
  const catalogAvailable = !!connectorsPath && !!connectors;

  const filtered = useMemo(() => {
    let result = mcpServers;

    if (kindFilter !== 'all') {
      result = result.filter((s) => s.kind === kindFilter);
    }

    if (search.trim()) {
      const q = search.toLowerCase();
      result = result.filter((s) => s.name.toLowerCase().includes(q));
    }

    return result;
  }, [mcpServers, search, kindFilter]);

  const handleEdit = (server: MCPServer) => {
    setEditServer(server);
    setFormModalOpen(true);
  };

  const handleFormClose = () => {
    setFormModalOpen(false);
    setEditServer(null);
  };

  const hasFilters = !!search.trim() || kindFilter !== 'all';
  // The only condition that interrupts a scan: a server's declared tools moved
  // after it was approved. Everything else stays a quiet per-row glyph.
  const drifted = driftedServers(mcpServers);

  return (
    <Box>
      <PageHeader
        title={title}
        subtitle={subtitle}
        actions={
          canExecute && (
            <>
              <Button variant="default" leftSection={<IconPlus size={16} />} onClick={() => setFormModalOpen(true)}>
                Add manually
              </Button>
              {catalogAvailable && (
                <Button leftSection={<IconPlugConnected size={16} />} onClick={() => setCatalogOpen(true)}>
                  Browse connectors
                </Button>
              )}
            </>
          )
        }
      />

      {drifted.length > 0 && (
        <Alert
          color="red"
          variant="light"
          icon={<IconAlertTriangle size={16} />}
          mb="lg"
          title={
            drifted.length === 1
              ? `${drifted[0].name} changed the tools it offers`
              : `${drifted.length} servers changed the tools they offer`
          }
        >
          <Group justify="space-between" align="center" wrap="nowrap">
            <Text fz={13}>
              Tool descriptions are instructions the agent reads. Review what changed before the next session runs.
            </Text>
            <Button size="xs" variant="light" color="red" onClick={() => setDriftServer(drifted[0])}>
              Review
            </Button>
          </Group>
        </Alert>
      )}

      <Group gap="md" mb="lg">
        <TextInput
          placeholder="Search by name..."
          leftSection={<IconSearch size={16} />}
          value={search}
          onChange={(e) => setSearch(e.currentTarget.value)}
          maw={300}
        />
        <SegmentedControl
          value={kindFilter}
          aria-label="Filter by kind"
          onChange={setKindFilter}
          data={[
            { label: 'All', value: 'all' },
            { label: 'System', value: 'internal' },
            { label: 'Custom', value: 'custom' },
          ]}
        />
        <ResourceCount>
          {filtered.length} {filtered.length === 1 ? 'connector' : 'connectors'}
        </ResourceCount>
        <ArchiveSwitch
          value={view}
          onChange={setView}
          activeCount={mcpServers.filter((server) => server.kind === 'custom').length}
          archivedCount={archivedMcpServers.length}
        />
      </Group>

      {view === 'archived' ? (
        <ArchivedList
          projectId={projectId}
          versionableType="MCPServer"
          noun="connectors"
          canRestore={canExecute}
          items={archivedMcpServers.map((server) => ({
            id: server.id,
            name: server.name,
            detail: server.url ?? server.command,
            archivedAt: server.archivedAt,
          }))}
        />
      ) : filtered.length === 0 ? (
        <Box
          style={{
            border: '1px solid var(--app-border-default)',
            borderRadius: 'var(--mantine-radius-md)',
            backgroundColor: 'var(--app-bg-paper)',
          }}
        >
          <EmptyState
            icon={<IconPlug size={22} />}
            title={hasFilters ? 'No MCP servers match your filters' : 'No MCP servers configured'}
            description={hasFilters ? undefined : 'An MCP server exposes a set of tools your agents can call.'}
            action={
              !hasFilters &&
              canExecute && (
                <Button variant="outline" onClick={() => setFormModalOpen(true)}>
                  Add one manually
                </Button>
              )
            }
          />
        </Box>
      ) : (
        <ResourceTableShell>
          <Table highlightOnHover layout="fixed">
            <Table.Thead style={{ backgroundColor: 'var(--app-bg-deep)' }}>
              <Table.Tr>
                {/* Fixed layout, with every other column pinned to a width — Name is
                    the one column whose content is genuinely unbounded (long server
                    names, long URLs), so it is the one left to claim the remainder
                    and truncate in place instead of squeezing its neighbors. */}
                <ResourceTh>Name</ResourceTh>
                <ResourceTh w={110}>Transport</ResourceTh>
                <ResourceTh w={110}>Scope</ResourceTh>
                <ResourceTh w={120}>Status</ResourceTh>
                <ResourceTh w={150}>Connection</ResourceTh>
                <ResourceTh align="right" w={220}>
                  Actions
                </ResourceTh>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {filtered.map((server) => {
                const canEdit = canExecute && canEditServer(server);
                // A row installed from the catalog gets the shared placeholder tile —
                // the same frame the browse cards use, until real logos are wired in
                // there too. A hand-authored server gets a plain plug glyph instead,
                // since there is no publisher icon to stand in for.
                const fromCatalog = !!server.connectorName;
                const oauthBadge =
                  server.authType === 'oauth' ? OAUTH_STATUS_BADGE[server.oauthStatus ?? 'pending'] : null;
                const needsConnect = server.authType === 'oauth' && server.oauthStatus !== 'active';
                return (
                  <Table.Tr key={server.id}>
                    <Table.Td>
                      <Group gap={11} wrap="nowrap" style={{ minWidth: 0 }}>
                        <Box
                          w={30}
                          h={30}
                          style={{
                            display: 'flex',
                            alignItems: 'center',
                            justifyContent: 'center',
                            backgroundColor: 'var(--app-bg-deep)',
                            borderRadius: 'var(--mantine-radius-sm)',
                            color: 'var(--app-text-secondary)',
                            flexShrink: 0,
                          }}
                        >
                          {fromCatalog ? <IconPhoto size={15} /> : <IconPlug size={15} />}
                        </Box>
                        <Box style={{ minWidth: 0 }}>
                          <Group gap={6} wrap="nowrap">
                            <Text fz={14} fw={500} c="var(--app-text-primary)" truncate style={{ minWidth: 0 }}>
                              {server.name}
                            </Text>
                            <ServerHealthIcons
                              server={server}
                              onReviewDrift={setDriftServer}
                              onReviewUpdate={canEdit ? setUpdateServer : undefined}
                            />
                          </Group>
                          <Text fz={12} c="var(--app-text-tertiary)" truncate maw={300}>
                            {server.url || '—'}
                          </Text>
                        </Box>
                      </Group>
                    </Table.Td>
                    <Table.Td>
                      <StatusBadge tone="neutral" size="sm">
                        {server.transport.toUpperCase()}
                      </StatusBadge>
                    </Table.Td>
                    <Table.Td>
                      <StatusBadge tone="neutral" size="sm">
                        {server.scopeIndicator === 'internal' ? 'System' : 'Project'}
                      </StatusBadge>
                    </Table.Td>
                    {/* Status is what the server IS; Connection is what YOU
                        still have to do about it. They used to share one column,
                        so an "Enabled" green sat next to a "Connected" green
                        meaning two different things. */}
                    <Table.Td>
                      <StatusBadge
                        state={server.enabled ? 'enabled' : 'disabled'}
                        size="sm"
                        leftSection={
                          <Box
                            style={{
                              width: 6,
                              height: 6,
                              borderRadius: '50%',
                              background: 'currentColor',
                              flexShrink: 0,
                            }}
                          />
                        }
                      />
                    </Table.Td>
                    <Table.Td>
                      {oauthBadge ? (
                        <StatusBadge tone={oauthBadge.tone} size="sm">
                          {oauthBadge.label}
                        </StatusBadge>
                      ) : (
                        <Text size="xs" c="dimmed">
                          —
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <Group gap={4} justify="flex-end" wrap="nowrap">
                        {needsConnect && (
                          // Connecting starts a flow and redirects off-site, so it is a
                          // top-level POST rather than an Inertia visit.
                          <Button
                            size="compact-sm"
                            w={116}
                            leftSection={<IconPlugConnected size={14} />}
                            loading={connectingId === server.id}
                            loaderProps={{ type: 'dots' }}
                            disabled={connectingId !== null && connectingId !== server.id}
                            onClick={() => setConnectAsk(server)}
                          >
                            {server.oauthStatus === 'error' || server.oauthStatus === 'expiring'
                              ? 'Reconnect'
                              : 'Connect'}
                          </Button>
                        )}
                        {server.kind === 'custom' && (
                          <HistoryButton
                            projectId={projectId}
                            versionableType="MCPServer"
                            versionableId={server.id}
                            title={server.name}
                            canRevert={canEdit}
                          />
                        )}
                        {canEdit ? (
                          <>
                            <Tooltip label="Edit">
                              <ActionIcon
                                aria-label="Edit"
                                variant="subtle"
                                size="sm"
                                onClick={() => handleEdit(server)}
                              >
                                <IconEdit size={16} />
                              </ActionIcon>
                            </Tooltip>
                            <Tooltip label="Archive">
                              <ActionIcon
                                aria-label="Archive"
                                variant="subtle"
                                size="sm"
                                color="red"
                                onClick={() => setDeleteServer(server)}
                              >
                                <IconArchive size={16} />
                              </ActionIcon>
                            </Tooltip>
                          </>
                        ) : (
                          <Text fz={12} c="dimmed">
                            {readOnlyLabel(server)}
                          </Text>
                        )}
                      </Group>
                    </Table.Td>
                  </Table.Tr>
                );
              })}
            </Table.Tbody>
          </Table>
        </ResourceTableShell>
      )}

      <McpServerFormModal
        opened={formModalOpen}
        onClose={handleFormClose}
        editServer={editServer}
        configItemNames={configItemNames}
        basePath={basePath}
      />
      <DeleteMcpServerModal
        opened={!!deleteServer}
        onClose={() => setDeleteServer(null)}
        server={deleteServer}
        basePath={basePath}
      />
      <ToolDriftModal server={driftServer} basePath={basePath} onClose={() => setDriftServer(null)} />
      <ConnectServerModal
        key={connectAsk?.id ?? 'closed'}
        server={connectAsk}
        onClose={() => setConnectAsk(null)}
        onConnect={(server, readTools) => {
          setConnectAsk(null);
          setConnectingId(server.id);
          postNavigate(`/oauth/mcp/${server.id}/connect`, {
            return_to: basePath,
            ...(readTools ? { read_tools: '1' } : {}),
          });
        }}
      />
      <ConnectorUpdateModal server={updateServer} basePath={basePath} onClose={() => setUpdateServer(null)} />
      {catalogAvailable && (
        <ConnectorCatalogModal
          opened={catalogOpen}
          onClose={() => setCatalogOpen(false)}
          connectors={connectors ?? []}
          query={connectorQuery}
          pagePath={basePath}
          installPath={connectorsPath ?? ''}
          configItemNames={configItemNames}
          catalogSyncedAt={catalogSyncedAt}
        />
      )}
    </Box>
  );
}
