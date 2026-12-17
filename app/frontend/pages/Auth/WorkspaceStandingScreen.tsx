import { Anchor, Button, Center, Paper, Stack, Text, Title } from '@mantine/core';

import { loginPath, newWorkspacePath } from 'shared/routes';
import { BrandLockup } from 'shared/ui';

import classes from './LoginPage.module.css';

/** Why a sign-in that proved the person found no workspace to let them into (Auth::WorkspaceStanding). */
export interface WorkspaceStanding {
  email: string;
  invitations: { workspace: string; invitedOn: string | null; expiresOn: string | null; expired: boolean }[];
  /** Requests to join, waiting on an administrator. */
  requests: string[];
  suspended: string[];
  removed: string[];
  /** Workspaces the person is a member of that are marked for deletion and admit nobody. */
  pendingDeletion: string[];
  supportEmail: string;
  domain: string;
  /** Whether the address's domain could still get a workspace of its own. */
  canCreateWorkspace: boolean;
}

// The server sends calendar days; read in UTC so no time zone moves them.
const day = (iso: string) =>
  new Intl.DateTimeFormat('en', { month: 'long', day: 'numeric', timeZone: 'UTC' }).format(
    new Date(`${iso}T00:00:00Z`),
  );

const Invitation = ({ invitation }: { invitation: WorkspaceStanding['invitations'][number] }) => {
  const { workspace, invitedOn, expiresOn, expired } = invitation;
  const invited = (
    <>
      <b>{workspace}</b> invited you{invitedOn ? ` on ${day(invitedOn)}` : ''}
    </>
  );

  if (expired)
    return (
      <Text size="sm">
        {invited}, but the invitation expired{expiresOn ? ` on ${day(expiresOn)}` : ''} before it was accepted. Ask an
        administrator of {workspace} to send a new one.
      </Text>
    );

  return (
    <Text size="sm">
      {invited}, and the invitation has not been accepted yet. Open the invitation email sent to this address
      {expiresOn ? `; its link works until ${day(expiresOn)}` : ''}.
    </Text>
  );
};

export function WorkspaceStandingScreen({ standing }: { standing: WorkspaceStanding }) {
  const {
    email,
    invitations,
    requests,
    suspended,
    removed,
    pendingDeletion,
    supportEmail,
    domain,
    canCreateWorkspace,
  } = standing;
  const waiting = invitations.length + requests.length + suspended.length + removed.length;
  const nothingKnown = waiting + pendingDeletion.length === 0;
  // Nothing can let the person in later: their only workspaces are closing.
  const closing = waiting === 0 && pendingDeletion.length > 0;

  return (
    <Paper className={classes.formCard} p="xl" radius="md" w="100%" maw={460} shadow="0 8px 32px rgba(0, 0, 0, 0.4)">
      <Center mb={32}>
        <BrandLockup />
      </Center>
      <Title order={3} ta="center" mb="sm" className={classes.noWorkspaceHeading}>
        {closing ? 'Workspace pending deletion' : 'No workspace to open yet'}
      </Title>
      <Stack gap="sm" mb="xl">
        <Text size="sm" c="dimmed">
          You signed in as <b>{email}</b>, but no workspace lets this address in{closing ? '' : ' yet'}.
        </Text>
        {invitations.map((invitation) => (
          <Invitation key={invitation.workspace} invitation={invitation} />
        ))}
        {requests.map((workspace) => (
          <Text key={workspace} size="sm">
            Your request to join <b>{workspace}</b> is waiting for one of its administrators to approve it.
          </Text>
        ))}
        {suspended.map((workspace) => (
          <Text key={workspace} size="sm">
            Your access to <b>{workspace}</b> is suspended. Ask one of its administrators to restore it.
          </Text>
        ))}
        {removed.map((workspace) => (
          <Text key={workspace} size="sm">
            You were removed from <b>{workspace}</b>. Ask one of its administrators to invite you again.
          </Text>
        ))}
        {pendingDeletion.map((workspace) => (
          <Text key={workspace} size="sm">
            <b>{workspace}</b> is pending deletion. Please contact support at{' '}
            <Anchor href={`mailto:${supportEmail}`}>{supportEmail}</Anchor> if this is a mistake.
          </Text>
        ))}
        {nothingKnown && (
          <Text size="sm">
            No workspace has added this address. Ask an administrator of your workspace to invite you.
          </Text>
        )}
        {canCreateWorkspace && (
          <Text size="sm" c="dimmed">
            Want a workspace of your own instead? <b>{domain}</b> does not have one yet.
          </Text>
        )}
      </Stack>
      <Stack gap="sm">
        {canCreateWorkspace && (
          <Button component="a" href={newWorkspacePath({ email })} fullWidth size="md">
            Create a workspace for {domain}
          </Button>
        )}
        <Button component="a" href={loginPath()} fullWidth size="md" variant="outline">
          Back to sign in
        </Button>
      </Stack>
    </Paper>
  );
}
