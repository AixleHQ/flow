import {
  ActionIcon,
  Alert,
  Anchor,
  Badge,
  Button,
  Group,
  Modal,
  Stack,
  Table,
  Text,
  Title,
  Tooltip,
} from '@mantine/core';
import { IconAlertTriangle, IconPencil, IconPlus, IconTrash } from '@tabler/icons-react';
import { type ReactNode, useState } from 'react';

import { formatDateTime } from 'shared/lib/formatDate';
import { companyProjectWorkflowRunPath } from 'shared/routes';

import { CopyValue } from './CopyValue';
import {
  confirmGoogleRoleDelete,
  connectGoogle,
  GOOGLE_NAME,
  type GoogleConnection,
  type GoogleProps,
  type GoogleRole,
  type GoogleVerifyResult,
  shortScope,
  verifyGoogleRole,
} from './googleActions';
import { GoogleRoleForm } from './GoogleRoleForm';
import { GoogleSetupPanel } from './GoogleSetupPanel';

export type { GoogleProps } from './googleActions';

type Verification =
  { pending: true } | { pending: false; result: GoogleVerifyResult } | { pending: false; error: string };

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

const scopeList = (scopes: string[]) => scopes.map(shortScope).join(', ');

// docs/design/google-integration.md §3.3
const ROLE_KINDS: { task: string; kind: 'Service account' | 'Bot user'; why: string }[] = [
  {
    task: 'BigQuery, Cloud Storage, Logging, any Google Cloud API',
    kind: 'Service account',
    why: 'IAM grants exactly what it may do, and no secret is stored anywhere',
  },
  {
    task: 'Read and edit Docs, Sheets and files shared with it; create files in a Shared drive',
    kind: 'Service account',
    why: 'It reaches what was shared with it and nothing else. It has no Drive storage of its own',
  },
  {
    task: 'Read a calendar shared with it; keep events without guests on a calendar of its own',
    kind: 'Service account',
    why: 'As above',
  },
  { task: 'Read, label and send mail', kind: 'Bot user', why: 'A service account has no mailbox' },
  {
    task: 'Meeting invitations, Meet links, events in people’s calendars',
    kind: 'Bot user',
    why: 'Google refuses attendees and Meet links from a service account, and may keep people’s calendars read-only to it',
  },
];

function RoleKindsSection() {
  return (
    <Section title="Which kind of role">
      <Text size="sm" c="dimmed">
        Use a service account unless the task needs a user. Flow stores nothing for it, so a breach of Flow yields no
        credential, and everything it can do shows in Google as IAM grants and shares.
      </Text>
      <Table.ScrollContainer minWidth={560}>
        <Table verticalSpacing={6} aria-label="Which kind of role">
          <Table.Thead>
            <Table.Tr>
              <Table.Th>Task</Table.Th>
              <Table.Th>Role</Table.Th>
              <Table.Th>Why</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {ROLE_KINDS.map((row) => (
              <Table.Tr key={row.task}>
                <Table.Td>
                  <Text size="sm">{row.task}</Text>
                </Table.Td>
                <Table.Td style={{ whiteSpace: 'nowrap' }}>
                  <Group gap={6} wrap="nowrap">
                    <Text size="sm">{row.kind}</Text>
                    {row.kind === 'Bot user' && (
                      <Badge size="xs" variant="light" color="gray">
                        Coming next
                      </Badge>
                    )}
                  </Group>
                </Table.Td>
                <Table.Td>
                  <Text size="sm" c="dimmed">
                    {row.why}
                  </Text>
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Table.ScrollContainer>
    </Section>
  );
}

function VerificationLine({ verification }: { verification: Verification }) {
  if (verification.pending) return null;
  if ('error' in verification)
    return (
      <Text size="xs" c="var(--app-danger-fg)">
        {verification.error}
      </Text>
    );
  const { result } = verification;
  if (result.ok)
    return (
      <Text size="xs" c="var(--app-success-fg)" style={{ wordBreak: 'break-all' }}>
        Verified: Google issued a token for {result.account_email} with {scopeList(result.scopes)}
      </Text>
    );
  return (
    <Stack gap={4}>
      <Text size="xs" c="var(--app-danger-fg)">
        {result.message}
      </Text>
      {result.failure === 'trust' && (
        <Group gap="xs" wrap="nowrap">
          <Text size="xs" c="dimmed" style={{ flexShrink: 0 }}>
            Member to grant
          </Text>
          <Text size="xs" ff="monospace" style={{ wordBreak: 'break-all' }}>
            {result.member}
          </Text>
          <CopyValue label="Member" value={result.member} />
        </Group>
      )}
    </Stack>
  );
}

interface RolesProps {
  projectId: number;
  connection: GoogleConnection;
  canManage: boolean;
}

function RolesSection({ projectId, connection, canManage }: RolesProps) {
  // 'new' while adding, a role while editing it.
  const [editing, setEditing] = useState<GoogleRole | 'new' | null>(null);
  const [verifications, setVerifications] = useState<Record<number, Verification>>({});
  const { roles } = connection;

  const verify = async (role: GoogleRole) => {
    setVerifications((current) => ({ ...current, [role.id]: { pending: true } }));
    let verification: Verification;
    try {
      verification = { pending: false, result: await verifyGoogleRole(projectId, role.id) };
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
          No roles yet. Set up the pool and the binding below for a service account, then add it here.
        </Text>
      ) : (
        <Table.ScrollContainer minWidth={560}>
          <Table verticalSpacing={6}>
            <Table.Thead>
              <Table.Tr>
                <Table.Th>Name</Table.Th>
                <Table.Th>Service account</Table.Th>
                <Table.Th>Scopes</Table.Th>
                <Table.Th>Token</Table.Th>
                {canManage && <Table.Th />}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {roles.map((role) => {
                const verification = verifications[role.id];
                return [
                  <Table.Tr key={role.id}>
                    <Table.Td style={{ whiteSpace: 'nowrap' }}>
                      <Text size="sm" fw={500}>
                        {role.name}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="xs" ff="monospace" style={{ wordBreak: 'break-all' }}>
                        {role.serviceAccountEmail}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="xs">{scopeList(role.scopes)}</Text>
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
                              onClick={() => confirmGoogleRoleDelete(projectId, role)}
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
                      <Table.Td colSpan={5} pt={0}>
                        <VerificationLine verification={verification} />
                      </Table.Td>
                    </Table.Tr>
                  ),
                ];
              })}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      )}
      {canManage && editing !== null && (
        <GoogleRoleForm
          key={editing === 'new' ? 'new' : editing.id}
          projectId={projectId}
          role={editing === 'new' ? null : editing}
          onDone={() => setEditing(null)}
        />
      )}
    </Section>
  );
}

function ActivitySection({ projectId, connection }: { projectId: number; connection: GoogleConnection }) {
  if (connection.activity.length === 0)
    return (
      <Section title="Activity">
        <Text size="sm" c="dimmed">
          No tokens issued yet.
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
              <Table.Th>Account</Table.Th>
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
                  <Text size="xs" ff="monospace" style={{ wordBreak: 'break-all' }}>
                    {entry.accountEmail}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Text size="sm">
                    {entry.workflowName
                      ? [entry.workflowName, entry.stepName].filter(Boolean).join(' · ')
                      : entry.subject}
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
  opened: boolean;
  onClose: () => void;
  projectId: number;
  google: GoogleProps;
}

// The project's Google Workspace & Cloud integration (docs/design/google-integration.md §8).
export function GoogleDialog({ opened, onClose, projectId, google }: Props) {
  const { connection } = google;
  const canManage = !!google.canManage;

  return (
    <Modal opened={opened && !!connection} onClose={onClose} title={GOOGLE_NAME} size="xl">
      {connection && (
        <Stack gap="lg">
          {connection.status !== 'active' && (
            <Alert color="yellow" icon={<IconAlertTriangle size={16} />} title="Disconnected">
              <Stack gap="xs" align="flex-start">
                <Text size="sm">
                  Google refuses every token from this project, so sessions that use these roles fail.
                </Text>
                {canManage && (
                  <Button size="xs" variant="light" onClick={() => connectGoogle(projectId)}>
                    Reconnect
                  </Button>
                )}
              </Stack>
            </Alert>
          )}

          <Text size="sm">
            Let workflow steps use Google with nothing stored in Flow. A service account you control reaches Google
            Cloud and the files and calendars people share with it, with no key anywhere.
          </Text>

          <RoleKindsSection />

          <Section title="Trust">
            <Text size="sm" c="dimmed">
              In Google Cloud, a Workload Identity pool with an OpenID Connect provider for this issuer and this
              attribute mapping lets Flow&apos;s tokens act as your service accounts. The commands below set it up.
            </Text>
            <TrustValue label="Issuer URL" value={connection.issuerUrl} />
            <TrustValue label="Attribute mapping" value={connection.attributeMapping} />
          </Section>

          <RolesSection projectId={projectId} connection={connection} canManage={canManage} />

          <Section title="Set up in Google Cloud">
            <GoogleSetupPanel projectId={projectId} connection={connection} />
          </Section>

          <ActivitySection projectId={projectId} connection={connection} />

          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
          </Group>
        </Stack>
      )}
    </Modal>
  );
}
