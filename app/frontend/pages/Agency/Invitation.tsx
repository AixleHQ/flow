import { Head, router, usePage } from '@inertiajs/react';
import { Button, Center, Paper, Stack, Text, Title } from '@mantine/core';
import { useState } from 'react';

import { agencyInvitationPath, loginPath, logoutPath } from 'shared/routes';
import { BrandLockup, PageShell } from 'shared/ui';

import { linkToken } from './linkToken';

interface Props {
  state: 'expired' | 'accept' | 'wrong_account';
  agencyName: string | null;
  invitedEmail: string | null;
  currentEmail: string | null;
  [key: string]: unknown;
}

function AgencyInvitation() {
  const { props, url } = usePage<Props>();
  const { state, agencyName, invitedEmail, currentEmail } = props;
  const invitationPath = agencyInvitationPath(linkToken(url));
  const [accepting, setAccepting] = useState(false);

  const accept = () => {
    setAccepting(true);
    router.post(invitationPath, {}, { onFinish: () => setAccepting(false) });
  };

  const logOutAndReturn = () => router.delete(logoutPath(), { onFinish: () => router.visit(invitationPath) });

  return (
    <PageShell variant="centered">
      <Head title="Agency invitation" />
      <Paper p="xl" radius="md" w="100%" maw={440} withBorder>
        <Center mb={24}>
          <BrandLockup />
        </Center>

        {state === 'expired' && (
          <Stack gap="md">
            <Title order={3} ta="center">
              Invitation link is no longer valid
            </Title>
            <Text ta="center" size="sm" c="dimmed">
              This invitation has expired or was already used. Ask an admin of the agency to send you a new one.
            </Text>
            <Button variant="default" fullWidth onClick={() => router.visit(loginPath())}>
              Go to login
            </Button>
          </Stack>
        )}

        {state === 'accept' && (
          <Stack gap="md">
            <Title order={3} ta="center">
              Join {agencyName}
            </Title>
            <Text ta="center" size="sm" c="dimmed">
              You are invited to the staff of <strong>{agencyName}</strong> as <strong>{invitedEmail}</strong>. The
              agency decides which of its clients you work in, and with which role.
            </Text>
            {!currentEmail && (
              <Text ta="center" size="sm" c="dimmed">
                Accepting signs you in as {invitedEmail}.
              </Text>
            )}
            <Button fullWidth loading={accepting} onClick={accept}>
              Accept invitation
            </Button>
          </Stack>
        )}

        {state === 'wrong_account' && (
          <Stack gap="md">
            <Title order={3} ta="center">
              This invitation is for someone else
            </Title>
            <Text ta="center" size="sm" c="dimmed">
              The invitation to <strong>{agencyName}</strong> was sent to <strong>{invitedEmail}</strong>, but you are
              signed in as <strong>{currentEmail}</strong>.
            </Text>
            <Button fullWidth onClick={logOutAndReturn}>
              Log out and continue
            </Button>
          </Stack>
        )}
      </Paper>
    </PageShell>
  );
}

export default AgencyInvitation;
