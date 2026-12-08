import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Box, Button, Group, Stack, Table, Text, Title } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconBuildingStore, IconExternalLink, IconMailForward, IconPlus, IconX } from '@tabler/icons-react';
import { useState } from 'react';

import { AgencyLayout, type AgencyPageProps } from 'layouts/AgencyLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import {
  agencyClientPath,
  agencyClientRequestPath,
  companyProjectsPath,
  resendAgencyClientRequestPath,
} from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { AccountStatusBadge } from './AccountStatusBadge';
import { AddClientModal } from './AddClientModal';
import { SOURCE_LABELS } from './sourceLabels';
import type { AgencyClient, AgencyClientRequest } from './types';

interface Props {
  clients: AgencyClient[];
  requests: AgencyClientRequest[];
}

const REQUEST_STATES: Record<AgencyClientRequest['state'], string> = {
  pending: 'Waiting for the client',
  awaiting_approval: 'Waiting for Aixle',
};

const workspaceOf = (request: AgencyClientRequest) =>
  (request.kind === 'proposal' ? request.workspaceName : request.companyName) ?? '—';

const whatOf = (request: AgencyClientRequest) => (request.kind === 'proposal' ? 'the proposal' : 'the request');

function ClientsTable({ clients, agencySlug }: { clients: AgencyClient[]; agencySlug: string }) {
  return (
    <ResourceTableShell>
      <Table highlightOnHover>
        <Table.Thead>
          <Table.Tr>
            <ResourceTh>Client</ResourceTh>
            <ResourceTh>Since</ResourceTh>
            <ResourceTh>Account status</ResourceTh>
            <ResourceTh>Your people</ResourceTh>
            <ResourceTh align="right">Workspace</ResourceTh>
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {clients.map((client) => (
            <Table.Tr key={client.id}>
              <Table.Td>
                <Anchor component={Link} href={agencyClientPath(agencySlug, client.id)} fw={500} size="sm">
                  {client.name}
                </Anchor>
              </Table.Td>
              <Table.Td>
                <Text size="sm">{formatDateMedium(client.since)}</Text>
                <Text size="xs" c="dimmed">
                  {SOURCE_LABELS[client.source]}
                </Text>
              </Table.Td>
              <Table.Td>
                <AccountStatusBadge status={client.accountStatus} />
              </Table.Td>
              <Table.Td>
                <Text size="sm">{client.peopleCount}</Text>
              </Table.Td>
              <Table.Td>
                <Group justify="flex-end">
                  {client.canOpen ? (
                    <Button
                      component={Link}
                      href={companyProjectsPath({ company_slug: client.slug })}
                      variant="default"
                      size="compact-sm"
                      rightSection={<IconExternalLink size={14} />}
                      aria-label={`Open ${client.name}`}
                    >
                      Open
                    </Button>
                  ) : (
                    <Text size="xs" c="dimmed">
                      You are not a member
                    </Text>
                  )}
                </Group>
              </Table.Td>
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </ResourceTableShell>
  );
}

function RequestsTable({
  requests,
  agencySlug,
  canManage,
}: {
  requests: AgencyClientRequest[];
  agencySlug: string;
  canManage: boolean;
}) {
  const resend = (request: AgencyClientRequest) =>
    router.post(resendAgencyClientRequestPath(agencySlug, request.id), {}, { preserveScroll: true });

  const withdraw = (request: AgencyClientRequest) =>
    modals.openConfirmModal({
      title: `Withdraw ${whatOf(request)}`,
      children: (
        <Text size="sm">
          {request.kind === 'proposal'
            ? `The link sent to ${request.email} stops working, and ${workspaceOf(request)} will not become your client.`
            : `${workspaceOf(request)}'s admins can no longer accept you.`}
        </Text>
      ),
      labels: { confirm: 'Withdraw', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(agencyClientRequestPath(agencySlug, request.id), { preserveScroll: true }),
    });

  return (
    <ResourceTableShell>
      <Table>
        <Table.Thead>
          <Table.Tr>
            <ResourceTh>Workspace</ResourceTh>
            <ResourceTh>Sent to</ResourceTh>
            <ResourceTh>State</ResourceTh>
            <ResourceTh>Expires</ResourceTh>
            {canManage && <ResourceTh align="right">Actions</ResourceTh>}
          </Table.Tr>
        </Table.Thead>
        <Table.Tbody>
          {requests.map((request) => (
            <Table.Tr key={request.id}>
              <Table.Td>
                <Text size="sm" fw={500}>
                  {workspaceOf(request)}
                </Text>
                <Text size="xs" c="dimmed">
                  {request.kind === 'proposal' ? 'New workspace' : 'Existing workspace'}
                </Text>
              </Table.Td>
              <Table.Td>
                <Text size="sm">{request.email}</Text>
                <Text size="xs" c="dimmed">
                  {request.requestedBy ? `by ${request.requestedBy}, ` : ''}
                  {formatDateMedium(request.createdAt)}
                </Text>
              </Table.Td>
              <Table.Td>
                <StatusBadge tone={request.state === 'pending' ? 'info' : 'warning'}>
                  {REQUEST_STATES[request.state]}
                </StatusBadge>
              </Table.Td>
              <Table.Td>
                <Text size="sm">{request.state === 'pending' ? formatDateMedium(request.expiresAt) : '—'}</Text>
              </Table.Td>
              {canManage && (
                <Table.Td>
                  <Group gap={4} justify="flex-end" wrap="nowrap">
                    {request.kind === 'proposal' && request.state === 'pending' && (
                      <Button
                        variant="subtle"
                        size="compact-xs"
                        leftSection={<IconMailForward size={14} />}
                        aria-label={`Resend the proposal to ${request.email}`}
                        onClick={() => resend(request)}
                      >
                        Resend
                      </Button>
                    )}
                    <Button
                      variant="subtle"
                      color="red"
                      size="compact-xs"
                      leftSection={<IconX size={14} />}
                      aria-label={`Withdraw ${whatOf(request)} to ${request.email}`}
                      onClick={() => withdraw(request)}
                    >
                      Withdraw
                    </Button>
                  </Group>
                </Table.Td>
              )}
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </ResourceTableShell>
  );
}

export default function AgencyClientsIndex({ clients, requests }: Props) {
  const { agency } = usePage<AgencyPageProps>().props;
  const [adding, setAdding] = useState(false);

  const addButton = agency.canManage ? (
    <Button leftSection={<IconPlus size={16} />} onClick={() => setAdding(true)}>
      Add a client
    </Button>
  ) : undefined;

  return (
    <AgencyLayout section="clients">
      <Head title="Clients" />
      <PageHeader title="Clients" subtitle="The workspaces your agency works in." actions={addButton} />

      <Stack gap="xl">
        {clients.length === 0 ? (
          <Box
            style={{
              border: '1px solid var(--app-border-default)',
              borderRadius: 'var(--mantine-radius-md)',
              backgroundColor: 'var(--app-bg-paper)',
            }}
          >
            <EmptyState
              icon={<IconBuildingStore size={22} />}
              title="No clients yet"
              description={
                agency.canManage
                  ? 'Propose a new workspace to a client, or ask an existing workspace to accept you.'
                  : 'An admin of your agency adds clients.'
              }
            />
          </Box>
        ) : (
          <ClientsTable clients={clients} agencySlug={agency.slug} />
        )}

        <Box component="section" aria-labelledby="client-requests-title">
          <Title id="client-requests-title" order={2} fz="lg" fw={600} mb="sm">
            Proposals and requests
          </Title>
          {requests.length === 0 ? (
            <Text size="sm" c="var(--app-text-tertiary)">
              Nothing waiting for an answer.
            </Text>
          ) : (
            <RequestsTable requests={requests} agencySlug={agency.slug} canManage={agency.canManage} />
          )}
        </Box>
      </Stack>

      {agency.canManage && <AddClientModal agencySlug={agency.slug} opened={adding} onClose={() => setAdding(false)} />}
    </AgencyLayout>
  );
}
