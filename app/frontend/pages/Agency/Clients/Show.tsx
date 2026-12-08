import { Head, Link, router, usePage } from '@inertiajs/react';
import { Anchor, Button, Card, Stack, Table, Text, Title } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconArrowLeft, IconExternalLink } from '@tabler/icons-react';
import { useState } from 'react';

import { AgencyLayout, type AgencyPageProps } from 'layouts/AgencyLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import { RoleTag } from 'shared/resources/members/MembersContent';
import { agencyClientsPath, agencyStaffIndexPath, companyProjectsPath, releaseAgencyClientPath } from 'shared/routes';
import { PageHeader } from 'shared/ui/PageHeader';

import { AccountStatusBadge } from './AccountStatusBadge';
import { SOURCE_LABELS } from './sourceLabels';
import type { AgencyClient, ClientPerson, Handover } from './types';

interface Props {
  client: AgencyClient;
  people: ClientPerson[];
  handover: Handover;
}

function People({
  people,
  agencyName,
  agencySlug,
}: {
  people: ClientPerson[];
  agencyName: string;
  agencySlug: string;
}) {
  return (
    <Card withBorder padding="lg" component="section" aria-labelledby="client-people-title">
      <Title id="client-people-title" order={2} fz="lg" fw={600} mb={4}>
        Your people here
      </Title>
      <Text size="sm" c="var(--app-text-secondary)" mb="md">
        Who works here, and in which role, is set on the{' '}
        <Anchor component={Link} href={agencyStaffIndexPath(agencySlug)} size="sm">
          Staff
        </Anchor>{' '}
        page.
      </Text>
      {people.length === 0 ? (
        <Text size="sm" c="var(--app-text-tertiary)">
          Nobody from {agencyName} works here yet.
        </Text>
      ) : (
        <Table>
          <Table.Thead>
            <Table.Tr>
              <Table.Th>Person</Table.Th>
              <Table.Th>Role</Table.Th>
              <Table.Th>Last ran an agent</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {people.map((person) => (
              <Table.Tr key={person.id}>
                <Table.Td>
                  <Text size="sm" fw={500}>
                    {person.name}
                  </Text>
                  <Text size="xs" c="dimmed">
                    {person.email}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <RoleTag role={person.role} />
                </Table.Td>
                <Table.Td>
                  <Text size="sm">{person.lastActiveAt ? formatDateMedium(person.lastActiveAt) : 'Never'}</Text>
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      )}
    </Card>
  );
}

function HandoverPanel({ handover, clientName }: { handover: Handover; clientName: string }) {
  const { triggers, peopleWithoutAgent } = handover;

  return (
    <Card withBorder padding="lg" component="section" aria-labelledby="client-handover-title">
      <Title id="client-handover-title" order={2} fz="lg" fw={600} mb={4}>
        Hand-over
      </Title>
      <Text size="sm" c="var(--app-text-secondary)" mb="md">
        What stops starting the day your people leave {clientName}. Hand it over to the client&apos;s own people first.
      </Text>
      <Stack gap="md">
        <div>
          <Text size="sm" fw={500} mb={6}>
            Triggers that run as your people
          </Text>
          {triggers.length === 0 ? (
            <Text size="sm" c="var(--app-text-tertiary)">
              None. Every trigger runs as the client&apos;s own people.
            </Text>
          ) : (
            <Stack gap={4} component="ul" m={0} p={0} style={{ listStyle: 'none' }}>
              {triggers.map((trigger) => (
                <Text key={trigger.id} component="li" size="sm">
                  {trigger.name ?? 'A trigger'} in {trigger.projectName}
                  {trigger.runsAs && <Text span c="dimmed">{` · runs as ${trigger.runsAs}`}</Text>}
                </Text>
              ))}
            </Stack>
          )}
        </div>
        <div>
          <Text size="sm" fw={500} mb={6}>
            The client&apos;s people with no agent connected
          </Text>
          {peopleWithoutAgent.length === 0 ? (
            <Text size="sm" c="var(--app-text-tertiary)">
              None. Everyone of theirs who can run work has an agent connected.
            </Text>
          ) : (
            <Text size="sm">{peopleWithoutAgent.map((person) => person.name).join(', ')}</Text>
          )}
        </div>
      </Stack>
    </Card>
  );
}

export default function AgencyClientShow({ client, people, handover }: Props) {
  const { agency } = usePage<AgencyPageProps>().props;
  const [releasing, setReleasing] = useState(false);

  const release = () =>
    modals.openConfirmModal({
      title: `Release ${client.name}`,
      children: (
        <Stack gap="xs">
          <Text size="sm">
            {client.name} stops being your client now. Your people lose their access to it at once; the workspace and
            everything in it stay with the client.
          </Text>
          {handover.triggers.length > 0 && (
            <Text size="sm">
              {handover.triggers.length === 1
                ? '1 trigger runs as one of your people and stops starting.'
                : `${handover.triggers.length} triggers run as your people and stop starting.`}
            </Text>
          )}
        </Stack>
      ),
      labels: { confirm: 'Release client', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => {
        setReleasing(true);
        router.post(releaseAgencyClientPath(agency.slug, client.id), {}, { onFinish: () => setReleasing(false) });
      },
    });

  return (
    <AgencyLayout section="clients">
      <Head title={client.name} />
      <Anchor component={Link} href={agencyClientsPath(agency.slug)} size="sm" c="var(--app-text-secondary)">
        <IconArrowLeft size={14} style={{ verticalAlign: 'middle' }} /> All clients
      </Anchor>
      <PageHeader
        title={client.name}
        meta={<AccountStatusBadge status={client.accountStatus} />}
        subtitle={`Your client since ${formatDateMedium(client.since)} · ${SOURCE_LABELS[client.source]}`}
        actions={
          <>
            {client.canOpen && (
              <Button
                component={Link}
                href={companyProjectsPath({ company_slug: client.slug })}
                variant="default"
                rightSection={<IconExternalLink size={16} />}
              >
                Open workspace
              </Button>
            )}
            {agency.canManage && (
              <Button color="red" variant="outline" loading={releasing} onClick={release}>
                Release client
              </Button>
            )}
          </>
        }
      />

      <Stack gap="lg">
        <People people={people} agencyName={agency.name} agencySlug={agency.slug} />
        <HandoverPanel handover={handover} clientName={client.name} />
      </Stack>
    </AgencyLayout>
  );
}
