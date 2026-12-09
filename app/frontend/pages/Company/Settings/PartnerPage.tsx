import { Head, router, usePage } from '@inertiajs/react';
import { Anchor, Badge, Button, Card, Group, Stack, Table, Text } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconBuildingStore } from '@tabler/icons-react';
import { useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import { RoleTag } from 'shared/resources/members/MembersContent';
import { acceptCompanyAgencyRequestPath, declineCompanyAgencyRequestPath } from 'shared/routes';
import { EmptyState } from 'shared/ui';
import type { SharedProps } from 'shared/ui';

import { SettingsTabs } from './SettingsTabs';

interface PartnerSpan {
  agencyName: string;
  since: string;
  until: string | null;
}

interface PartnerPerson {
  id: number;
  name: string;
  email: string;
  role: 'admin' | 'employee' | 'viewer';
  lastActiveAt: string | null;
}

interface HandoverTrigger {
  id: number;
  name: string | null;
  eventType: string;
  projectId: number;
  projectName: string;
  runsAs: string | null;
}

interface Handover {
  triggers: HandoverTrigger[];
  peopleWithoutAgent: { id: number; name: string }[];
}

interface Partner extends PartnerSpan {
  contactEmail: string | null;
  people: PartnerPerson[];
  handover: Handover;
}

interface AgencyRequest {
  id: number;
  agencyName: string;
  requestedBy: string | null;
  createdAt: string;
  expiresAt: string;
  needsApproval: boolean;
}

interface PageProps extends SharedProps {
  partner: Partner | null;
  past: PartnerSpan[];
  requests: AgencyRequest[];
  awaitingApproval: AgencyRequest[];
  canAnswer: boolean;
}

const SUPPORT_EMAIL = 'support@aixle.com';

function RequestCard({
  request,
  companyName,
  canAnswer,
}: {
  request: AgencyRequest;
  companyName: string;
  canAnswer: boolean;
}) {
  const [busy, setBusy] = useState(false);
  const post = (path: string) => {
    setBusy(true);
    router.post(path, {}, { preserveScroll: true, onFinish: () => setBusy(false) });
  };

  const accept = () =>
    modals.openConfirmModal({
      title: `Accept ${request.agencyName}?`,
      children: (
        <Text size="sm">
          {request.agencyName}&apos;s people get into {companyName} with the roles the agency gives them, and run agents
          on the agency&apos;s own model accounts. You see who they are here and in Members, but you cannot remove them
          or change their role: only we can end the partnership.
        </Text>
      ),
      labels: { confirm: 'Accept', cancel: 'Cancel' },
      onConfirm: () => post(acceptCompanyAgencyRequestPath(request.id)),
    });

  return (
    <Card withBorder padding="lg">
      <Stack gap="sm">
        <Group justify="space-between" wrap="nowrap">
          <Text fw={600}>{request.agencyName} asks to work in this workspace</Text>
          <Badge color="yellow">Waiting for you</Badge>
        </Group>
        <Text size="sm" c="var(--app-text-secondary)">
          {request.requestedBy ? `${request.requestedBy} asked` : 'Asked'} on {formatDateMedium(request.createdAt)} ·
          expires on {formatDateMedium(request.expiresAt)}
        </Text>
        <Text size="sm" c="var(--app-text-secondary)">
          If you accept, {request.agencyName}&apos;s people work in {companyName} as members with the roles the agency
          gives them, and test on the agency&apos;s own model accounts.
          {request.needsApproval && ' This workspace already pays us, so we confirm the partnership before it starts.'}
        </Text>
        {canAnswer ? (
          <Group>
            <Button loading={busy} onClick={accept}>
              Accept
            </Button>
            <Button variant="default" disabled={busy} onClick={() => post(declineCompanyAgencyRequestPath(request.id))}>
              Decline
            </Button>
          </Group>
        ) : (
          <Text size="sm" c="var(--app-text-tertiary)">
            Only the workspace&apos;s own admins can answer.
          </Text>
        )}
      </Stack>
    </Card>
  );
}

function AwaitingApprovalCard({ request }: { request: AgencyRequest }) {
  return (
    <Card withBorder padding="lg">
      <Group justify="space-between" wrap="nowrap" mb="xs">
        <Text fw={600}>{request.agencyName}</Text>
        <Badge color="gray">Waiting for us</Badge>
      </Group>
      <Text size="sm" c="var(--app-text-secondary)">
        Accepted. {request.agencyName} starts working here once we have confirmed the partnership.
      </Text>
    </Card>
  );
}

function PeopleTable({ partner }: { partner: Partner }) {
  if (partner.people.length === 0) {
    return (
      <Text size="sm" c="var(--app-text-tertiary)">
        Nobody from {partner.agencyName} works here yet.
      </Text>
    );
  }

  return (
    <Table>
      <Table.Thead>
        <Table.Tr>
          <Table.Th>Person</Table.Th>
          <Table.Th>Role</Table.Th>
          <Table.Th>Last ran an agent</Table.Th>
        </Table.Tr>
      </Table.Thead>
      <Table.Tbody>
        {partner.people.map((person) => (
          <Table.Tr key={person.id}>
            <Table.Td>
              <Text size="sm" fw={500}>
                {person.name}
              </Text>
              <Text size="xs" c="dimmed">
                {person.email} · via {partner.agencyName}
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
  );
}

function HandoverCard({ partner }: { partner: Partner }) {
  const { triggers, peopleWithoutAgent } = partner.handover;

  return (
    <Card withBorder padding="lg">
      <Text component="h3" fz="lg" fw={600} m={0} mb={4}>
        Hand-over
      </Text>
      <Text size="sm" c="var(--app-text-secondary)" mb="md">
        What stops starting the day {partner.agencyName}&apos;s people leave. Handing it over is the agency&apos;s job.
      </Text>
      <Stack gap="md">
        <div>
          <Text size="sm" fw={500} mb={6}>
            Triggers that run as {partner.agencyName}&apos;s people
          </Text>
          {triggers.length === 0 ? (
            <Text size="sm" c="var(--app-text-tertiary)">
              None. Every trigger runs as your own people.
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
            Your people with no agent connected
          </Text>
          {peopleWithoutAgent.length === 0 ? (
            <Text size="sm" c="var(--app-text-tertiary)">
              None. Everyone who can run work here has an agent connected.
            </Text>
          ) : (
            <Text size="sm">{peopleWithoutAgent.map((person) => person.name).join(', ')}</Text>
          )}
        </div>
      </Stack>
    </Card>
  );
}

function PartnerCard({ partner }: { partner: Partner }) {
  return (
    <Card withBorder padding="lg">
      <Stack gap="md">
        <div>
          <Group gap="sm">
            <Text component="h3" fz="xl" fw={600} m={0}>
              {partner.agencyName}
            </Text>
            <Badge color="green" variant="light">
              Partner
            </Badge>
          </Group>
          <Text size="sm" c="var(--app-text-secondary)" mt={4}>
            Working in this workspace since {formatDateMedium(partner.since)}
            {partner.until && `, until ${formatDateMedium(partner.until)}`}
            {partner.contactEmail && (
              <>
                {' · '}
                Contact: <Anchor href={`mailto:${partner.contactEmail}`}>{partner.contactEmail}</Anchor>
              </>
            )}
          </Text>
          <Text size="sm" c="var(--app-text-secondary)" mt={4}>
            Its people test on {partner.agencyName}&apos;s own model accounts. Their sessions still take this
            workspace&apos;s workers.
          </Text>
        </div>
        <PeopleTable partner={partner} />
      </Stack>
    </Card>
  );
}

function PastPartners({ past }: { past: PartnerSpan[] }) {
  return (
    <Card withBorder padding="lg">
      <Text component="h3" fz="lg" fw={600} m={0} mb="sm">
        Past partners
      </Text>
      <Stack gap={4} component="ul" m={0} p={0} style={{ listStyle: 'none' }}>
        {past.map((span) => (
          <Text key={`${span.agencyName}-${span.since}`} component="li" size="sm">
            {span.agencyName}
            <Text span c="dimmed">
              {` · ${formatDateMedium(span.since)} – ${formatDateMedium(span.until)}`}
            </Text>
          </Text>
        ))}
      </Stack>
    </Card>
  );
}

export default function PartnerPage() {
  const { partner, past, requests, awaitingApproval, canAnswer, currentUser } = usePage<PageProps>().props;
  const companyName = currentUser?.currentCompany?.name ?? '';

  return (
    <AuthLayout>
      <Head title="Partner — Company Settings" />
      <SettingsTabs active="partner" companyName={companyName}>
        <Stack gap="md" maw={880}>
          <Text fz="sm" c="dimmed" maw={640}>
            An agency that works in {companyName} for you: who it is, since when, and its people here.
          </Text>

          {requests.map((request) => (
            <RequestCard key={request.id} request={request} companyName={companyName} canAnswer={canAnswer} />
          ))}
          {awaitingApproval.map((request) => (
            <AwaitingApprovalCard key={request.id} request={request} />
          ))}

          {partner ? (
            <>
              <PartnerCard partner={partner} />
              <HandoverCard partner={partner} />
            </>
          ) : (
            requests.length === 0 &&
            awaitingApproval.length === 0 && (
              <Card withBorder padding={0}>
                <EmptyState
                  icon={<IconBuildingStore size={22} />}
                  title="No partner works here"
                  description="When an agency asks to work in this workspace, its request shows up here for you to answer."
                />
              </Card>
            )
          )}

          {past.length > 0 && <PastPartners past={past} />}

          <Text size="sm" c="var(--app-text-tertiary)">
            Only we can end a partnership or take one of a partner&apos;s people out of this workspace. To ask for
            either, contact support at <Anchor href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</Anchor>.
          </Text>
        </Stack>
      </SettingsTabs>
    </AuthLayout>
  );
}
