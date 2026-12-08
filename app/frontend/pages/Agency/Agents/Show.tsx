import { Link, router, usePage } from '@inertiajs/react';
import { ActionIcon, Box, Button, Card, Group, Image, Stack, Text } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconChevronDown, IconChevronUp, IconPlugConnected, IconRobot, IconTrash } from '@tabler/icons-react';
import { useState } from 'react';

import type { AgentCredential } from '@/types/generated';
import { AgencyLayout, type AgencyPageProps } from 'layouts/AgencyLayout';

import { formatDateMedium, formatDateTimeShort, formatExpiry } from 'shared/lib/formatDate';
import { agencyAgentPath, agencyAgentsPath, connectAgencyAgentsPath } from 'shared/routes';
import { agentLogoSrc } from 'shared/ui/agentLogos';
import { AGENT_RUNTIMES, isAgentType } from 'shared/ui/agentRuntimes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { StatusBadge, type StatusTone } from 'shared/ui/StatusBadge';

type Props = AgencyPageProps & {
  credentials: AgentCredential[];
  runtimeOrder: string[];
  connectClientName: string | null;
};

const STATUS_BADGE: Record<AgentCredential['connectionStatus'], { tone: StatusTone; label: string }> = {
  active: { tone: 'success', label: 'Connected' },
  expiring: { tone: 'warning', label: 'Expiring soon' },
  expired: { tone: 'danger', label: 'Expired' },
  error: { tone: 'danger', label: 'Sign-in required' },
};

const productName = (agentType: string) => (isAgentType(agentType) ? AGENT_RUNTIMES[agentType].productName : agentType);

function CredentialMeta({ credential }: { credential: AgentCredential }) {
  return (
    <>
      <Text size="xs" c="dimmed">
        {credential.signedInAt
          ? `Signed in ${formatDateTimeShort(credential.signedInAt)}`
          : `Connected ${formatDateMedium(credential.createdAt)}`}
        {credential.lastUsedAt ? ` · Last used ${formatDateMedium(credential.lastUsedAt)}` : ' · Not used yet'}
        {credential.loginExpiresAt && ` · Expires ${formatExpiry(credential.loginExpiresAt)}`}
      </Text>
      {credential.quotaExhaustedUntil && (
        <Text size="xs" c="var(--app-warning-fg)">
          Passed over until {formatDateTimeShort(credential.quotaExhaustedUntil)}: quota used up
        </Text>
      )}
      {!credential.quotaExhaustedUntil && !credential.launchable && (
        <Text size="xs" c="var(--app-danger-fg)">
          Passed over: sign in again to use it
        </Text>
      )}
      {credential.refreshError && (
        <Text size="xs" c="var(--app-danger-fg)">
          {credential.refreshError}
        </Text>
      )}
    </>
  );
}

function AgentsShow() {
  const { agency, credentials, connectClientName } = usePage<Props>().props;
  const [reordering, setReordering] = useState(false);
  const connectPath = connectAgencyAgentsPath(agency.slug);

  const move = (index: number, offset: -1 | 1) => {
    const order = credentials.map((credential) => credential.agentType);
    [order[index], order[index + offset]] = [order[index + offset], order[index]];
    setReordering(true);
    router.patch(
      agencyAgentsPath(agency.slug),
      { runtime_order: order },
      { preserveScroll: true, onFinish: () => setReordering(false) },
    );
  };

  const disconnect = (credential: AgentCredential) => {
    const name = productName(credential.agentType);
    modals.openConfirmModal({
      title: `Disconnect ${name}`,
      children: (
        <Text size="sm">
          Every client you work in for {agency.name} stops using this login at once. Sessions already running are
          unaffected.
        </Text>
      ),
      labels: { confirm: 'Disconnect', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(agencyAgentPath(agency.slug, credential.id), { preserveScroll: true }),
    });
  };

  const connectButton = connectClientName ? (
    <Button component={Link} href={connectPath} leftSection={<IconPlugConnected size={16} />}>
      Connect an agent
    </Button>
  ) : (
    <Button disabled leftSection={<IconPlugConnected size={16} />}>
      Connect an agent
    </Button>
  );

  return (
    <AgencyLayout section="agents">
      <PageHeader
        title="My agents"
        subtitle={`Your own agent logins for ${agency.name}. Every client you work in runs your steps on them, in the order below.`}
        actions={connectButton}
      />

      <Text size="sm" c="var(--app-text-secondary)" mb="lg">
        {connectClientName
          ? `Connecting opens your profile in ${connectClientName}; the login you connect there is stored for ${agency.name} and used in every client you work in.`
          : 'You need at least one client to connect an agent from.'}
      </Text>

      {credentials.length === 0 ? (
        <EmptyState
          icon={<IconRobot size={22} />}
          title="No agents connected yet"
          description="Connect one login per runtime once, and every client you work in can use it."
        />
      ) : (
        <Stack gap="sm">
          <Text id="agency-run-order" size="xs" fw={600} c="dimmed" tt="uppercase">
            Run order
          </Text>
          <Text size="sm" c="var(--app-text-secondary)">
            A step that pins no runtime starts on the first agent below that can run; one whose login has expired or
            whose quota is used up is passed over for the next.
          </Text>
          <Box
            component="ol"
            aria-labelledby="agency-run-order"
            m={0}
            p={0}
            style={{ listStyle: 'none', display: 'flex', flexDirection: 'column', gap: 'var(--mantine-spacing-sm)' }}
          >
            {credentials.map((credential, index) => {
              const name = productName(credential.agentType);
              const logo = agentLogoSrc(credential.agentType);
              const status = STATUS_BADGE[credential.connectionStatus];
              const needsSignIn = credential.connectionStatus === 'expired' || credential.connectionStatus === 'error';
              return (
                <Card key={credential.id} component="li" withBorder padding="md">
                  <Group justify="space-between" wrap="nowrap" align="center">
                    <Group gap="md" wrap="nowrap" align="center" style={{ minWidth: 0 }}>
                      <Stack gap={0} align="center">
                        <ActionIcon
                          variant="subtle"
                          color="gray"
                          size="sm"
                          aria-label={`Move ${name} up`}
                          disabled={reordering || index === 0}
                          onClick={() => move(index, -1)}
                        >
                          <IconChevronUp size={14} />
                        </ActionIcon>
                        <Text size="sm" fw={600}>
                          {index + 1}
                        </Text>
                        <ActionIcon
                          variant="subtle"
                          color="gray"
                          size="sm"
                          aria-label={`Move ${name} down`}
                          disabled={reordering || index === credentials.length - 1}
                          onClick={() => move(index, 1)}
                        >
                          <IconChevronDown size={14} />
                        </ActionIcon>
                      </Stack>
                      {logo && <Image src={logo} alt="" w={28} h={28} fit="contain" />}
                      <Box style={{ minWidth: 0 }}>
                        <Text fw={600}>{name}</Text>
                        <CredentialMeta credential={credential} />
                      </Box>
                    </Group>
                    <Group gap="xs" wrap="nowrap">
                      <StatusBadge tone={status.tone}>{status.label}</StatusBadge>
                      {needsSignIn && connectClientName && (
                        <Button component={Link} href={connectPath} variant="outline" size="xs">
                          Sign in again
                        </Button>
                      )}
                      <ActionIcon
                        variant="subtle"
                        color="red"
                        aria-label={`Disconnect ${name}`}
                        onClick={() => disconnect(credential)}
                      >
                        <IconTrash size={16} />
                      </ActionIcon>
                    </Group>
                  </Group>
                </Card>
              );
            })}
          </Box>
        </Stack>
      )}
    </AgencyLayout>
  );
}

export default AgentsShow;
