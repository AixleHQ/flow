import { Head, router, usePage } from '@inertiajs/react';
import {
  Alert,
  Badge,
  Button,
  Checkbox,
  Code,
  CopyButton,
  Group,
  List,
  Paper,
  PasswordInput,
  Stack,
  Switch,
  Table,
  Text,
  TextInput,
  Title,
} from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconCheck, IconCopy } from '@tabler/icons-react';
import { useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { formatDateTime } from 'shared/lib/formatDate';
import { companySettingsGoogleWorkspaceConnectionPath, companySettingsGoogleWorkspacePath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { SettingsTabs } from './SettingsTabs';

interface Preset {
  key: string;
  label: string;
  description: string;
  writes: boolean;
  allowed: boolean;
}

interface Connection {
  id: number;
  name: string | null;
  account: string | null;
  permissions: string[];
  status: 'connected' | 'needs_reconnect';
  connectedAt: string;
}

interface PageProps extends SharedProps {
  company: { name: string };
  callbackUrl: string;
  client: { clientId: string } | null;
  personalConnections: boolean;
  presets: Preset[];
  connections: Connection[];
  errors?: { base?: string };
}

const WRITE_BADGES: Record<string, string> = { mail_write: 'Can send mail', calendar_write: 'Can change events' };

function ClientForm({
  client,
  callbackUrl,
  personalConnections,
  presets,
}: Pick<PageProps, 'client' | 'callbackUrl' | 'personalConnections' | 'presets'>) {
  const [clientId, setClientId] = useState(client?.clientId ?? '');
  const [clientSecret, setClientSecret] = useState('');
  const [personal, setPersonal] = useState(personalConnections);
  const [allowed, setAllowed] = useState<string[]>(
    presets.filter((preset) => preset.allowed).map((preset) => preset.key),
  );
  const [saving, setSaving] = useState(false);

  const toggle = (key: string, checked: boolean) =>
    setAllowed((current) => (checked ? [...current, key] : current.filter((item) => item !== key)));

  const save = () => {
    setSaving(true);
    router.patch(
      companySettingsGoogleWorkspacePath(),
      { client_id: clientId, client_secret: clientSecret, personal_connections: personal, presets: allowed },
      { preserveScroll: true, onFinish: () => setSaving(false), onSuccess: () => setClientSecret('') },
    );
  };

  return (
    <Paper p="md" radius="md" withBorder>
      <Stack gap="md">
        <Title order={5}>OAuth client</Title>
        <List type="ordered" spacing="xs" size="sm">
          <List.Item>
            In a Google Cloud project of your Workspace organisation, open Google Auth Platform → Audience and set it to
            Internal.
          </List.Item>
          <List.Item>
            <Stack gap={4}>
              <span>Clients → Create client → Web application, and add this Authorized redirect URI:</span>
              <Group gap="xs" wrap="nowrap">
                <Code>{callbackUrl}</Code>
                <CopyButton value={callbackUrl}>
                  {({ copied, copy }) => (
                    <Button
                      size="compact-xs"
                      variant="light"
                      leftSection={copied ? <IconCheck size={14} /> : <IconCopy size={14} />}
                      onClick={copy}
                    >
                      {copied ? 'Copied' : 'Copy'}
                    </Button>
                  )}
                </CopyButton>
              </Group>
            </Stack>
          </List.Item>
          <List.Item>
            Enable the APIs of the permissions you allow: Gmail API, Google Calendar API, Google Meet REST API, Google
            Drive API.
          </List.Item>
          <List.Item>Paste the client ID and secret here.</List.Item>
        </List>

        <TextInput
          label="Client ID"
          placeholder="1234567890-abc.apps.googleusercontent.com"
          value={clientId}
          onChange={(event) => setClientId(event.currentTarget.value)}
        />
        <PasswordInput
          label="Client secret"
          placeholder={client ? 'Stored — leave blank to keep' : undefined}
          value={clientSecret}
          onChange={(event) => setClientSecret(event.currentTarget.value)}
        />

        <Switch
          label="People may connect their own Google account"
          checked={personal}
          onChange={(event) => setPersonal(event.currentTarget.checked)}
        />

        <Stack gap="xs">
          <Text fw={500} size="sm">
            Permissions people may grant
          </Text>
          {presets.map((preset) => (
            <Checkbox
              key={preset.key}
              checked={allowed.includes(preset.key)}
              onChange={(event) => toggle(preset.key, event.currentTarget.checked)}
              label={
                <Group gap="xs">
                  <span>{preset.label}</span>
                  {preset.writes && (
                    <Badge size="xs" color="orange" variant="light">
                      {WRITE_BADGES[preset.key] ?? 'Writes'}
                    </Badge>
                  )}
                </Group>
              }
              description={preset.description}
            />
          ))}
        </Stack>

        <Group>
          <Button loading={saving} onClick={save}>
            Save
          </Button>
        </Group>
      </Stack>
    </Paper>
  );
}

function ConnectionsTable({ connections, presets }: { connections: Connection[]; presets: Preset[] }) {
  const presetOf = (key: string) => presets.find((preset) => preset.key === key);

  const confirmRemove = (connection: Connection) =>
    modals.openConfirmModal({
      title: 'Remove connection',
      children: (
        <Text size="sm">
          Removes {connection.name ?? 'this person'}&apos;s connection and revokes Flow&apos;s access at Google. They
          can connect again.
        </Text>
      ),
      labels: { confirm: 'Remove', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(companySettingsGoogleWorkspaceConnectionPath(connection.id)),
    });

  return (
    <Paper p="md" radius="md" withBorder>
      <Stack gap="sm">
        <Title order={5}>Connected people</Title>
        {connections.length === 0 ? (
          <Text size="sm" c="dimmed">
            Nobody has connected yet.
          </Text>
        ) : (
          <Table.ScrollContainer minWidth={560}>
            <Table verticalSpacing="sm">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>Person</Table.Th>
                  <Table.Th>Permissions</Table.Th>
                  <Table.Th />
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {connections.map((connection) => (
                  <Table.Tr key={connection.id}>
                    <Table.Td>
                      <Group gap="xs" wrap="nowrap">
                        <Text size="sm">{connection.name ?? '—'}</Text>
                        {connection.status === 'needs_reconnect' && (
                          <StatusBadge tone="warning" style={{ minWidth: 'max-content' }}>
                            Needs reconnect
                          </StatusBadge>
                        )}
                      </Group>
                      {connection.account && (
                        <Text size="xs" c="dimmed">
                          {connection.account}
                        </Text>
                      )}
                      <Text size="xs" c="dimmed">
                        Connected {formatDateTime(connection.connectedAt)}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      {connection.permissions.length === 0 ? (
                        '—'
                      ) : (
                        <Group gap={4}>
                          {connection.permissions.map((key) => (
                            <Badge
                              key={key}
                              size="sm"
                              variant="light"
                              color={presetOf(key)?.writes ? 'orange' : 'gray'}
                              tt="none"
                            >
                              {presetOf(key)?.label ?? key}
                            </Badge>
                          ))}
                        </Group>
                      )}
                    </Table.Td>
                    <Table.Td style={{ whiteSpace: 'nowrap' }}>
                      <Button
                        size="compact-sm"
                        variant="subtle"
                        color="red"
                        aria-label={`Remove ${connection.name ?? connection.account ?? 'connection'}`}
                        onClick={() => confirmRemove(connection)}
                      >
                        Remove
                      </Button>
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
        )}
      </Stack>
    </Paper>
  );
}

export default function GoogleWorkspacePage() {
  const { company, callbackUrl, client, personalConnections, presets, connections, errors } =
    usePage<PageProps>().props;

  const confirmRemoveClient = () =>
    modals.openConfirmModal({
      title: 'Remove client',
      children: (
        <Text size="sm">
          Every person&apos;s connection made through this client ends, and Flow&apos;s access is revoked at Google.
        </Text>
      ),
      labels: { confirm: 'Remove client', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(companySettingsGoogleWorkspacePath()),
    });

  return (
    <AuthLayout>
      <Head title="Google Workspace — company settings" />
      <SettingsTabs active="googleWorkspace" companyName={company.name}>
        <Stack gap="md" maw={760}>
          <Text size="sm" c="dimmed">
            Let your people connect their own Google Workspace account, so agents in their own tasks can read their
            mail, calendar and meetings. They connect through an OAuth client your company creates in its own Google
            Cloud project, with the Internal audience: only your domain&apos;s users can use it, and Google asks for no
            app verification. Google Cloud APIs and files shared with a robot account are reached through a service
            account in Cloud access instead.
          </Text>

          {errors?.base && <Alert color="red">{errors.base}</Alert>}

          <ClientForm
            key={client?.clientId ?? 'none'}
            client={client}
            callbackUrl={callbackUrl}
            personalConnections={personalConnections}
            presets={presets}
          />

          <ConnectionsTable connections={connections} presets={presets} />

          {client && (
            <Paper p="md" radius="md" withBorder>
              <Group justify="space-between">
                <Stack gap={2}>
                  <Text fw={500}>Remove client</Text>
                  <Text size="sm" c="dimmed">
                    Ends every connection made through it.
                  </Text>
                </Stack>
                <Button color="red" variant="light" onClick={confirmRemoveClient}>
                  Remove client
                </Button>
              </Group>
            </Paper>
          )}
        </Stack>
      </SettingsTabs>
    </AuthLayout>
  );
}
