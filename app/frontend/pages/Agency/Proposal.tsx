import { Head, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Button, Center, Checkbox, List, Paper, Stack, Text, Title } from '@mantine/core';
import { useState } from 'react';

import {
  agencyProposalPath,
  legalPrivacyPolicyPath,
  legalTermsOfServicePath,
  legalTermsOfUsePath,
  loginPath,
  logoutPath,
} from 'shared/routes';
import { BrandLockup, PageShell, type SharedProps } from 'shared/ui';

import { linkToken } from './linkToken';

type Refusal = string | string[];

type Props = Partial<SharedProps> & {
  state: 'expired' | 'wrong_account' | 'create';
  agencyName: string | null;
  workspaceName: string | null;
  email: string | null;
  /** Whether the creator ticks the Terms for the company. */
  terms: boolean;
  /** Keys arrive camelCased (the Inertia prop transformer runs over errors too). */
  errors?: Record<string, Refusal>;
};

const joined = (...refusals: (Refusal | undefined)[]) => refusals.flat().filter(Boolean).join(' ') || undefined;

const NewTab = ({ href, children }: { href: string; children: React.ReactNode }) => (
  <Anchor href={href} target="_blank" rel="noopener noreferrer" inherit>
    {children}
  </Anchor>
);

function CreateForm({ path, props }: { path: string; props: Props }) {
  const { agencyName, workspaceName, email, terms, currentUser, errors = {} } = props;
  const [acceptTerms, setAcceptTerms] = useState(false);
  const [creating, setCreating] = useState(false);
  const domain = email?.split('@')[1] ?? '';
  const otherRefusals = Object.entries(errors).flatMap(([key, refusal]) => (key === 'acceptTerms' ? [] : refusal));

  const create = (event: React.FormEvent) => {
    event.preventDefault();
    setCreating(true);
    router.post(path, { accept_terms: acceptTerms }, { onFinish: () => setCreating(false) });
  };

  return (
    <form onSubmit={create}>
      <Stack gap="md">
        <Title order={3} ta="center">
          Create {workspaceName}
        </Title>
        <Text ta="center" size="sm" c="dimmed">
          <strong>{agencyName}</strong> proposed a workspace for your company. Nothing exists yet: it is created when
          you confirm here.
        </Text>
        <List size="sm" spacing="xs" c="var(--app-text-secondary)">
          <List.Item>
            You become its first administrator, as <strong>{email}</strong>.
          </List.Item>
          {domain && (
            <List.Item>
              Everyone signing in from <strong>{domain}</strong> joins this workspace.
            </List.Item>
          )}
          <List.Item>
            {agencyName}&apos;s people work in the workspace, with the roles the agency gives them, and run agents on
            the agency&apos;s own model accounts. Settings → Partner shows who they are.
          </List.Item>
          <List.Item>It starts on the free trial, on one worker; add a card to keep going after that.</List.Item>
        </List>
        {!currentUser && (
          <Text size="sm" c="dimmed">
            Creating it signs you in as {email}.
          </Text>
        )}
        {otherRefusals.length > 0 && (
          <Alert color="red" variant="light">
            {otherRefusals.join(' ')}
          </Alert>
        )}
        {terms && (
          <Checkbox
            required
            checked={acceptTerms}
            onChange={(event) => setAcceptTerms(event.currentTarget.checked)}
            error={joined(errors.acceptTerms)}
            label={
              <>
                I am authorized to bind this organization and accept the{' '}
                <NewTab href={legalTermsOfServicePath()}>Terms of Service</NewTab> on its behalf, and I accept the{' '}
                <NewTab href={legalTermsOfUsePath()}>Aixle User Terms of Use</NewTab>.
              </>
            }
            description={
              <>
                Our <NewTab href={legalPrivacyPolicyPath()}>Privacy Policy</NewTab> describes how we handle your
                information.
              </>
            }
          />
        )}
        <Button type="submit" fullWidth loading={creating}>
          Create workspace
        </Button>
      </Stack>
    </form>
  );
}

function AgencyProposal() {
  const { props, url } = usePage<Props>();
  const { state, agencyName, email, currentUser } = props;
  const path = agencyProposalPath(linkToken(url));

  return (
    <PageShell variant="centered">
      <Head title="Workspace proposal" />
      <Paper p="xl" radius="md" w="100%" maw={480} withBorder>
        <Center mb={24}>
          <BrandLockup />
        </Center>

        {state === 'expired' && (
          <Stack gap="md">
            <Title order={3} ta="center">
              This link is no longer valid
            </Title>
            <Text ta="center" size="sm" c="dimmed">
              The proposal has expired, was withdrawn or was already used. Ask the agency to send a new one.
            </Text>
            <Button variant="default" fullWidth onClick={() => router.visit(loginPath())}>
              Go to login
            </Button>
          </Stack>
        )}

        {state === 'wrong_account' && (
          <Stack gap="md">
            <Title order={3} ta="center">
              This proposal is for someone else
            </Title>
            <Text ta="center" size="sm" c="dimmed">
              {agencyName} sent it to <strong>{email}</strong>, but you are signed in as{' '}
              <strong>{currentUser?.email}</strong>.
            </Text>
            <Button fullWidth onClick={() => router.delete(logoutPath(), { onFinish: () => router.visit(path) })}>
              Log out and continue
            </Button>
          </Stack>
        )}

        {state === 'create' && <CreateForm path={path} props={props} />}
      </Paper>
    </PageShell>
  );
}

export default AgencyProposal;
