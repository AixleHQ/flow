import { Stack, Text } from '@mantine/core';

/** A domain that already has a workspace the person is not in (Auth::ClaimedDomain). */
export interface ClaimedDomain {
  domain: string;
  /** Absent until the workspace has proved the domain. */
  workspaceName: string | null;
  /** The sign-ins it accepts that add someone at the domain to it. */
  joinMethods: string[];
  approvalRequired: boolean;
  /** The person is already in this workspace. Optional: a page served by an older pod does not send it. */
  member?: boolean;
}

const oneOf = (items: string[]) => new Intl.ListFormat('en', { type: 'disjunction' }).format(items);

export const ClaimedDomainNotice = ({
  claim,
  // A buyer holding a subscription is not looking for an invitation: what they
  // need is their subscription applied, which the paragraph after this offers.
  // Two different asks side by side read as contradictory advice.
  inviteOffered = true,
}: {
  claim: ClaimedDomain;
  inviteOffered?: boolean;
}) => {
  const { domain, workspaceName, joinMethods, approvalRequired, member } = claim;
  const workspace = workspaceName ? <b>{workspaceName}</b> : 'that workspace';

  if (member)
    return (
      <Text size="sm" c="var(--app-text-secondary)">
        <b>{domain}</b> belongs to the {workspace} workspace, and you are already in it.
      </Text>
    );

  return (
    <Stack gap="xs">
      <Text size="sm" c="var(--app-text-secondary)">
        {workspaceName ? (
          <>
            <b>{domain}</b> belongs to the <b>{workspaceName}</b> workspace.
          </>
        ) : (
          <>
            A workspace already uses <b>{domain}</b>.
          </>
        )}
      </Text>
      {joinMethods.length > 0 && (
        <Text size="sm" c="var(--app-text-secondary)">
          Sign in with <b>{oneOf(joinMethods)}</b>{' '}
          {approvalRequired ? (
            <>to ask to join {workspace}; one of its administrators approves the request.</>
          ) : (
            <>and you join {workspace} straight away.</>
          )}
        </Text>
      )}
      {inviteOffered && (
        <Text size="sm" c="var(--app-text-secondary)">
          {joinMethods.length > 0 ? 'Or ask' : 'Ask'} an administrator of {workspace} to invite you.
        </Text>
      )}
    </Stack>
  );
};
