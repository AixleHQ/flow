import {
  ActionIcon,
  Anchor,
  Badge,
  Button,
  Code,
  CopyButton,
  Group,
  List,
  Stack,
  Table,
  Text,
  Title,
  Tooltip,
} from '@mantine/core';
import { IconPencil, IconPlus, IconTrash } from '@tabler/icons-react';
import { type ReactNode, useState } from 'react';

import { formatDateTime } from 'shared/lib/formatDate';
import { companyProjectWorkflowRunPath } from 'shared/routes';

import {
  type AzureConnection,
  type AzureRole,
  type AzureVerifyResult,
  azureKindLabel,
  confirmAzureRoleDelete,
  federatedCredentialCommand,
  roleAssignmentCommand,
  verifyAzureRole,
} from './azureActions';
import { AzureRoleForm } from './AzureRoleForm';
import { CopyValue } from './CopyValue';
import { RolePermissions } from './RolePermissions';

type Verification =
  { pending: true } | { pending: false; result: AzureVerifyResult } | { pending: false; error: string };

const Section = ({ title, action, children }: { title: string; action?: ReactNode; children: ReactNode }) => (
  <Stack gap="xs">
    <Group justify="space-between">
      <Title order={5}>{title}</Title>
      {action}
    </Group>
    {children}
  </Stack>
);

const TrustValue = ({ label, value }: { label: string; value: string }) => (
  <Group gap="xs" wrap="nowrap">
    <Text size="sm" c="dimmed" w={130} style={{ flexShrink: 0 }}>
      {label}
    </Text>
    <Text size="sm" ff="monospace" style={{ wordBreak: 'break-all' }}>
      {value}
    </Text>
    <CopyValue label={label} value={value} />
  </Group>
);

const minutes = (seconds: number) => `${Math.round(seconds / 60)} min`;

const subscriptionList = (subscriptions: AzureVerifyResult['subscriptions']) =>
  subscriptions.map((s) => `${s.name} (${s.id})`).join(', ');

function VerificationLine({ verification }: { verification: Verification }) {
  if (verification.pending) return null;
  if ('error' in verification)
    return (
      <Text size="xs" c="var(--app-danger-fg)">
        {verification.error}
      </Text>
    );
  const { result } = verification;
  if (!result.ok)
    return (
      <Text size="xs" c="var(--app-danger-fg)">
        {result.message}
      </Text>
    );
  const graph = graphLine(result.graph_permissions);
  return (
    <Stack gap={2}>
      <Text size="xs" c="var(--app-success-fg)" style={{ wordBreak: 'break-all' }}>
        {result.subscriptions.length > 0
          ? `Verified: Entra issued a token; the identity sees ${subscriptionList(result.subscriptions)}`
          : 'Verified: Entra issued a token. The identity sees no subscription yet: grant it a role on one to use Azure Resource Manager.'}
      </Text>
      {graph && (
        <Text size="xs" style={{ wordBreak: 'break-all' }}>
          {graph}
        </Text>
      )}
      <RoleAssignments assignments={result.role_assignments} />
    </Stack>
  );
}

const graphLine = (permissions: AzureVerifyResult['graph_permissions']) => {
  if (permissions === undefined) return null;
  if (permissions === null) return 'Microsoft Graph: Flow could not get a Graph token to read its permissions.';
  if (permissions.length === 0)
    return 'Microsoft Graph: no application permissions yet. See What the role can do below.';
  return `Microsoft Graph: ${permissions.join(', ')}`;
};

const INLINE_ACTIONS = 5;

function ActionList({ label, actions }: { label?: string; actions: string[] }) {
  const [open, setOpen] = useState(false);
  if (actions.length === 0) return <>{label ? `${label} none` : 'none'}</>;
  const shown = open ? actions : actions.slice(0, INLINE_ACTIONS);
  const hidden = actions.length - shown.length;
  return (
    <>
      {label && `${label} `}
      <Text span size="xs" ff="monospace">
        {shown.join(', ')}
      </Text>
      {hidden > 0 && (
        <>
          {' '}
          <Anchor component="button" type="button" size="xs" onClick={() => setOpen(true)}>
            +{hidden} more
          </Anchor>
        </>
      )}
    </>
  );
}

function RoleAssignments({ assignments }: { assignments: AzureVerifyResult['role_assignments'] }) {
  if (assignments === undefined) return null;
  if (assignments === null)
    return (
      <Text size="xs">Azure: Flow cannot show its role assignments: it may not read its own role assignments.</Text>
    );
  if (assignments.length === 0)
    return <Text size="xs">Azure: no role assignments yet. See What the role can do below.</Text>;
  return (
    <Stack gap={2}>
      {assignments.map((a) => (
        <Text key={`${a.role}|${a.scope}`} size="xs" style={{ wordBreak: 'break-all' }}>
          Azure: {a.role} on {a.scope}: <ActionList actions={a.actions} />
          {a.data_actions.length > 0 && (
            <>
              ; <ActionList label="data:" actions={a.data_actions} />
            </>
          )}
        </Text>
      ))}
    </Stack>
  );
}

function PermissionsHint({ role }: { role: AzureRole }) {
  return (
    <RolePermissions
      trust="federated credential"
      cloud="Azure"
      label={`Permission command for ${role.name}`}
      command={roleAssignmentCommand(role)}
    >
      <Text size="sm" c="dimmed">
        {role.kind === 'managed_identity'
          ? 'Microsoft Graph needs application permissions, which a managed identity gets through the Graph API only.'
          : 'Microsoft Graph needs application permissions on the app registration, with admin consent.'}
      </Text>
    </RolePermissions>
  );
}

function SetupCommand({ role, connection }: { role: AzureRole; connection: AzureConnection }) {
  const command = federatedCredentialCommand(role, connection.issuerUrl, connection.audience);
  return (
    <Stack gap={4}>
      <Group gap="xs" wrap="nowrap">
        <Text size="xs" c="dimmed" style={{ flexShrink: 0 }}>
          Subject
        </Text>
        <Text size="xs" ff="monospace">
          {role.subject}
        </Text>
        <CopyValue label="Subject" value={role.subject} />
      </Group>
      <Code block aria-label={`Federated credential for ${role.name}`}>
        {command}
      </Code>
      <Group justify="flex-end">
        <CopyButton value={command}>
          {({ copied, copy }) => (
            <Button size="compact-xs" variant="light" onClick={copy} aria-label={`Copy command for ${role.name}`}>
              {copied ? 'Copied' : 'Copy command'}
            </Button>
          )}
        </CopyButton>
      </Group>
    </Stack>
  );
}

interface RolesProps {
  projectId: number;
  connection: AzureConnection;
  canManage: boolean;
}

function RolesSection({ projectId, connection, canManage }: RolesProps) {
  // 'new' while adding, a role while editing it.
  const [editing, setEditing] = useState<AzureRole | 'new' | null>(null);
  const [verifications, setVerifications] = useState<Record<number, Verification>>({});
  const { roles } = connection;
  const columns = canManage ? 5 : 4;

  const verify = async (role: AzureRole) => {
    setVerifications((current) => ({ ...current, [role.id]: { pending: true } }));
    let verification: Verification;
    try {
      verification = { pending: false, result: await verifyAzureRole(projectId, role.id) };
    } catch (e) {
      verification = { pending: false, error: e instanceof Error ? e.message : 'Flow could not verify the role' };
    }
    setVerifications((current) => ({ ...current, [role.id]: verification }));
  };

  return (
    <Section
      title="Roles"
      action={
        canManage &&
        editing === null && (
          <Button size="xs" variant="light" leftSection={<IconPlus size={14} />} onClick={() => setEditing('new')}>
            Add role
          </Button>
        )
      }
    >
      {roles.length === 0 ? (
        <Text size="sm" c="dimmed">
          No roles yet. Add the app registration or managed identity, then give it the federated credential shown under
          the role.
        </Text>
      ) : (
        <Table.ScrollContainer minWidth={560}>
          <Table verticalSpacing={6} layout="fixed">
            <Table.Thead>
              <Table.Tr>
                <Table.Th>Name</Table.Th>
                <Table.Th>Identity</Table.Th>
                <Table.Th>Subscription</Table.Th>
                <Table.Th w={80}>Token</Table.Th>
                {canManage && <Table.Th w={140} />}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {roles.map((role) => {
                const verification = verifications[role.id];
                return [
                  <Table.Tr key={role.id}>
                    <Table.Td>
                      <Group gap={6}>
                        <Text size="sm" fw={500} style={{ wordBreak: 'break-word' }}>
                          {role.name}
                        </Text>
                        {role.allowDrafts && (
                          <Badge size="xs" variant="light" color="gray">
                            Drafts
                          </Badge>
                        )}
                      </Group>
                    </Table.Td>
                    <Table.Td>
                      <Text size="xs">{azureKindLabel(role.kind)}</Text>
                      <Text size="xs" ff="monospace" c="dimmed" style={{ wordBreak: 'break-all' }}>
                        {role.clientId}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="xs" ff="monospace" style={{ wordBreak: 'break-all' }}>
                        {role.subscriptionId ?? '—'}
                      </Text>
                    </Table.Td>
                    <Table.Td style={{ whiteSpace: 'nowrap' }}>
                      <Text size="sm">{minutes(role.tokenLifetimeSeconds)}</Text>
                    </Table.Td>
                    {canManage && (
                      <Table.Td>
                        <Group gap={4} justify="flex-end" wrap="nowrap">
                          <Button
                            size="compact-xs"
                            variant="light"
                            aria-label={`Verify ${role.name}`}
                            loading={verification?.pending}
                            onClick={() => void verify(role)}
                          >
                            Verify
                          </Button>
                          <Tooltip label="Edit">
                            <ActionIcon
                              aria-label={`Edit ${role.name}`}
                              variant="subtle"
                              size="sm"
                              onClick={() => setEditing(role)}
                            >
                              <IconPencil size={16} />
                            </ActionIcon>
                          </Tooltip>
                          <Tooltip label="Delete">
                            <ActionIcon
                              aria-label={`Delete ${role.name}`}
                              variant="subtle"
                              size="sm"
                              color="red"
                              onClick={() => confirmAzureRoleDelete(projectId, role)}
                            >
                              <IconTrash size={16} />
                            </ActionIcon>
                          </Tooltip>
                        </Group>
                      </Table.Td>
                    )}
                  </Table.Tr>,
                  verification && !verification.pending && (
                    <Table.Tr key={`${role.id}-verification`}>
                      <Table.Td colSpan={columns} pt={0}>
                        <VerificationLine verification={verification} />
                      </Table.Td>
                    </Table.Tr>
                  ),
                  <Table.Tr key={`${role.id}-setup`}>
                    <Table.Td colSpan={columns} pt={0}>
                      <Stack gap="sm">
                        <SetupCommand role={role} connection={connection} />
                        <PermissionsHint role={role} />
                      </Stack>
                    </Table.Td>
                  </Table.Tr>,
                ];
              })}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      )}
      {canManage && editing !== null && (
        <AzureRoleForm
          key={editing === 'new' ? 'new' : editing.id}
          projectId={projectId}
          role={editing === 'new' ? null : editing}
          onDone={() => setEditing(null)}
        />
      )}
    </Section>
  );
}

function ActivitySection({ projectId, connection }: { projectId: number; connection: AzureConnection }) {
  if (connection.activity.length === 0)
    return (
      <Section title="Activity">
        <Text size="sm" c="dimmed">
          No credentials issued yet.
        </Text>
      </Section>
    );

  return (
    <Section title="Activity">
      <Table.ScrollContainer minWidth={560}>
        <Table verticalSpacing={6}>
          <Table.Thead>
            <Table.Tr>
              <Table.Th>When</Table.Th>
              <Table.Th>Role</Table.Th>
              <Table.Th>Issued</Table.Th>
              <Table.Th>Workflow and session</Table.Th>
              <Table.Th>Run</Table.Th>
              <Table.Th>User</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {connection.activity.map((entry) => (
              <Table.Tr key={entry.id}>
                <Table.Td>
                  <Text size="sm">{formatDateTime(entry.createdAt)}</Text>
                </Table.Td>
                <Table.Td>
                  <Text size="sm">{entry.roleName}</Text>
                </Table.Td>
                <Table.Td>
                  <Text size="xs" ff={entry.resource ? 'monospace' : undefined} style={{ wordBreak: 'break-all' }}>
                    {entry.resource ? `Token for ${entry.resource}` : 'Signed assertion'}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Text size="sm">
                    {entry.workflowName ? [entry.workflowName, entry.stepName].filter(Boolean).join(' · ') : '—'}
                  </Text>
                </Table.Td>
                <Table.Td>
                  {entry.workflowRunId ? (
                    <Anchor size="sm" href={companyProjectWorkflowRunPath(projectId, entry.workflowRunId)}>
                      #{entry.workflowRunId}
                    </Anchor>
                  ) : (
                    <Text size="sm" c="dimmed">
                      —
                    </Text>
                  )}
                </Table.Td>
                <Table.Td>
                  <Text size="sm">{entry.userName ?? '—'}</Text>
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Table.ScrollContainer>
    </Section>
  );
}

interface Props {
  projectId: number;
  connection: AzureConnection;
  canManage: boolean;
}

// The Azure tab of the project's Cloud access (docs/design/cloud-access-integration.md §4.4).
export function AzurePanel({ projectId, connection, canManage }: Props) {
  return (
    <Stack gap="lg">
      <Text size="sm">
        Let workflow steps act as an Entra identity you control, an app registration or a user-assigned managed
        identity, with no secret or certificate stored anywhere.
      </Text>

      <Section title="Trust">
        <Text size="sm" c="dimmed">
          Each role&apos;s identity gets a federated credential for this issuer and audience, with the role&apos;s own
          subject. The command under each role creates it.
        </Text>
        <TrustValue label="Issuer URL" value={connection.issuerUrl} />
        <TrustValue label="Audience" value={connection.audience} />
        <List size="sm" c="dimmed" spacing={2}>
          <List.Item>
            Entra matches the issuer, subject and audience exactly and case-sensitively: copy them, don&apos;t retype
            them.
          </List.Item>
          <List.Item>An identity holds at most 20 federated credentials.</List.Item>
          <List.Item>A new credential can take a minute to apply. Verify again if the first try is refused.</List.Item>
        </List>
      </Section>

      <RolesSection projectId={projectId} connection={connection} canManage={canManage} />

      <ActivitySection projectId={projectId} connection={connection} />
    </Stack>
  );
}
