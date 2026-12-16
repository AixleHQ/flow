import { Head, router, useForm, usePage } from '@inertiajs/react';
import {
  Anchor,
  Button,
  Center,
  Checkbox,
  Divider,
  Group,
  Paper,
  PasswordInput,
  Stack,
  Text,
  TextInput,
  Title,
} from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconArrowLeft } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';

import { type ClaimedDomain, ClaimedDomainNotice } from 'shared/components/ClaimedDomainNotice';
import { GoogleLoginButton } from 'shared/components/GoogleLoginButton';
import { loginIdentifyPath, loginPath, newPasswordResetPath, newWorkspacePath } from 'shared/routes';
import { BrandLockup, LegalLinks, PageShell } from 'shared/ui';

import classes from './LoginPage.module.css';
import { MicrosoftLoginButton } from './MicrosoftLoginButton';
import { PasswordlessOptions } from './PasswordlessOptions';
import { type WorkspaceStanding, WorkspaceStandingScreen } from './WorkspaceStandingScreen';

interface PageProps {
  error?: string;
  email?: string;
  /** Redirect providers this installation offers. Absent means Google only. */
  oauthProviders?: string[];
  passwordlessMethods?: string[];
  /** Present only on step two, once an address has been given. */
  step?: 'credentials';
  /** Absent when no workspace claims the address's domain. */
  companyName?: string | null;
  /** Exactly what this workspace accepts. Nothing else is drawn. */
  methods?: string[];
  deadEnd?: boolean;
  /** Set on step two for a domain no workspace claims, where anyone may sign their company up. */
  canCreateWorkspace?: boolean;
  /** Set only on the redirect from a sign-in that left the person outside their domain's workspace. */
  claimedDomain?: ClaimedDomain | null;
  /** Set only on the redirect from a sign-in that proved the person but found no workspace to let them into. */
  workspaceStanding?: WorkspaceStanding | null;
  flash?: { notice?: unknown; alert?: unknown };
  [key: string]: unknown;
}

const ERROR_MESSAGES: Record<string, string> = {
  pending_approval:
    'You signed in, but no workspace lets you in yet. If you were invited, open the invitation email; otherwise ask an administrator of your workspace.',
  no_active_membership: 'You no longer have access to any workspace. Please contact your company administrator.',
  deactivated: 'Your account has been deactivated. Please contact your company administrator.',
  account_deleted: 'This account has been deleted. Please contact your company administrator.',
  oauth_failed: 'Failed to authenticate with Google. Please try again.',
  oauth_error: 'An error occurred during authentication. Please try again.',
  super_admin_password_only:
    'Administrator accounts sign in at /admin/login, with a password and an authentication code.',
  link_required:
    'An account already exists for that address. Sign in the way you usually do, then link this method under Profile → Security → Sign-in methods.',
  link_expired:
    'Your session ended before the link finished, so nothing was linked. Sign in, then link the method again from Profile → Security.',
  no_workspace: 'No workspace matches that email address. Please contact your administrator.',
  domain_has_workspace: 'Your email domain already has a workspace, and signing in that way did not add you to it.',
  too_many_attempts: 'Too many attempts from this connection. Try again in an hour.',
};

function NoWorkspaceScreen() {
  return (
    <Paper className={classes.formCard} p="xl" radius="md" w="100%" maw={420} shadow="0 8px 32px rgba(0, 0, 0, 0.4)">
      <Center mb={32}>
        <BrandLockup />
      </Center>
      <Title order={3} ta="center" mb="sm" className={classes.noWorkspaceHeading}>
        No workspace for your domain
      </Title>
      <Text size="sm" c="dimmed" ta="center" mb="xl">
        Your email domain isn&apos;t linked to a workspace. Contact your admin or use your work email.
      </Text>
      <Button component="a" href={loginPath()} fullWidth size="md" variant="outline">
        Back to login
      </Button>
    </Paper>
  );
}

// Without the details (a reload, or a link someone shared) the screen still
// says what happened, but names no workspace.
function DomainHasWorkspaceScreen({ claim }: { claim?: ClaimedDomain | null }) {
  return (
    <Paper className={classes.formCard} p="xl" radius="md" w="100%" maw={420} shadow="0 8px 32px rgba(0, 0, 0, 0.4)">
      <Center mb={32}>
        <BrandLockup />
      </Center>
      <Title order={3} ta="center" mb="sm" className={classes.noWorkspaceHeading}>
        Your domain already has a workspace
      </Title>
      <Stack gap="xs" mb="xl">
        <Text size="sm" c="dimmed">
          Signing in that way did not add you to it.
        </Text>
        {claim ? (
          <ClaimedDomainNotice claim={claim} />
        ) : (
          <Text size="sm" c="dimmed">
            Sign in with another method it accepts, or ask one of its administrators to invite you.
          </Text>
        )}
      </Stack>
      <Button component="a" href={loginPath()} fullWidth size="md" variant="outline">
        Back to sign in
      </Button>
    </Paper>
  );
}

// Split by step. The address is settled on step one and is not editable on
// step two, so a complaint about it there would have nowhere to appear.
const emailSchema = z.string().min(1, 'Email is required').email('Invalid email format');
const passwordSchema = z.string().min(1, 'Password is required');

const LoginPage = () => {
  const { error, email: prefillEmail, oauthProviders } = usePage<PageProps>().props;
  // Absent (an older server, or a page rendered without the prop) falls back to
  // Google alone, which is what this app offered before Microsoft existed.
  const providers = oauthProviders ?? ['google'];
  const step = usePage<PageProps>().props.step;
  const companyName = usePage<PageProps>().props.companyName;
  const acceptedMethods = (usePage<PageProps>().props.methods as string[] | undefined) ?? [];
  const deadEnd = usePage<PageProps>().props.deadEnd === true;
  const canCreateWorkspace = usePage<PageProps>().props.canCreateWorkspace === true;
  const passwordless = (usePage<PageProps>().props.passwordlessMethods as string[] | undefined) ?? [];
  const claimedDomain = usePage<PageProps>().props.claimedDomain;
  const workspaceStanding = usePage<PageProps>().props.workspaceStanding;
  const errorShownRef = useRef(false);
  const [clientErrors, setClientErrors] = useState<Record<string, string | undefined>>({});

  // The invitation flow links here as /login?email=... (echoed back by
  // sessions#new) so the invitee only has to type their password.
  const { data, setData, post, processing, errors } = useForm({
    email: prefillEmail ?? '',
    password: '',
    rememberMe: false,
  });

  // A finished password reset lands here with a notice.
  const flash = usePage<PageProps>().props.flash;
  const shownFlashRef = useRef<typeof flash>(undefined);
  useEffect(() => {
    if (!flash || flash === shownFlashRef.current) return;
    shownFlashRef.current = flash;
    if (typeof flash.notice === 'string') notifications.show({ message: flash.notice, color: 'green' });
    if (typeof flash.alert === 'string') notifications.show({ message: flash.alert, color: 'red' });
  }, [flash]);

  useEffect(() => {
    // The screen below says it in full; the toast's one line would only repeat it worse.
    if (error && !errorShownRef.current && !workspaceStanding) {
      const message = ERROR_MESSAGES[error] || 'Authentication failed. Please try again.';
      notifications.show({ message, color: 'red' });
      errorShownRef.current = true;
    }
  }, [error, workspaceStanding]);

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    const result = passwordSchema.safeParse(data.password);
    if (!result.success) {
      setClientErrors({ password: result.error.issues[0].message });
      return;
    }
    setClientErrors({});
    post('/login', {
      // A sign-in the server refused still succeeds as a request: it lands back here with an error.
      onSuccess: (page) => {
        if (!page.props.error) notifications.show({ message: 'Welcome back!', color: 'green' });
      },
    });
  };

  const identify = (e: React.FormEvent) => {
    e.preventDefault();
    const result = emailSchema.safeParse(data.email.trim());
    if (!result.success) {
      setClientErrors({ email: result.error.issues[0].message });
      return;
    }
    setClientErrors({});
    router.post(loginIdentifyPath(), { email: data.email.trim() });
  };

  const emailField = (
    <TextInput
      label="Email"
      value={data.email}
      onChange={(e) => {
        setData('email', e.currentTarget.value);
        if (clientErrors.email) setClientErrors((prev) => ({ ...prev, email: undefined }));
      }}
      placeholder="you@company.com"
      error={clientErrors.email || errors.email}
      autoComplete="username"
      autoFocus
      classNames={{ input: classes.input, label: classes.label }}
    />
  );

  const brand = (
    <Center mb={32}>
      <BrandLockup />
    </Center>
  );

  const card = (children: React.ReactNode) => (
    <>
      <Paper className={classes.formCard} p="xl" radius="md" w="100%" maw={420} shadow="0 8px 32px rgba(0, 0, 0, 0.4)">
        {brand}
        {children}
        <Text ta="center" size="xs" c="dimmed" mt="lg" className={classes.subtitle}>
          AI Agent Orchestration Platform
        </Text>
      </Paper>
      <LegalLinks mt="md" />
    </>
  );

  if (error === 'no_workspace') {
    return (
      <PageShell variant="centered">
        <Head title="Sign in — Aixle Flow" />
        <NoWorkspaceScreen />
      </PageShell>
    );
  }

  if (error === 'pending_approval' && workspaceStanding) {
    return (
      <PageShell variant="centered">
        <Head title="Sign in — Aixle Flow" />
        <WorkspaceStandingScreen standing={workspaceStanding} />
      </PageShell>
    );
  }

  if (error === 'domain_has_workspace') {
    return (
      <PageShell variant="centered">
        <Head title="Sign in — Aixle Flow" />
        <DomainHasWorkspaceScreen claim={claimedDomain} />
      </PageShell>
    );
  }

  // Step two. Only what this workspace actually accepts is drawn — a method it
  // does not take is never offered and then refused.
  if (step === 'credentials') {
    const address = prefillEmail ?? data.email;
    return (
      <PageShell variant="centered">
        <Head title={`Sign in to ${companyName ?? 'Aixle Flow'}`} />
        {card(
          <Stack gap="md">
            <Button
              variant="default"
              size="compact-sm"
              radius="xl"
              leftSection={<IconArrowLeft size={14} />}
              onClick={() => router.get(loginPath())}
              style={{ alignSelf: 'flex-start' }}
            >
              {address}
            </Button>

            {deadEnd ? (
              <Text size="sm" c="dimmed">
                {companyName} accepts no sign-in method at the moment. Ask an administrator of that workspace to turn
                one on.
              </Text>
            ) : (
              <>
                {acceptedMethods.includes('password') && (
                  <form onSubmit={handleSubmit}>
                    <Stack gap="md">
                      <PasswordInput
                        label="Password"
                        value={data.password}
                        onChange={(e) => {
                          setData('password', e.currentTarget.value);
                          if (clientErrors.password) setClientErrors((prev) => ({ ...prev, password: undefined }));
                        }}
                        placeholder="••••••••"
                        error={clientErrors.password || errors.password}
                        autoComplete="current-password"
                        autoFocus
                        classNames={{
                          input: classes.input,
                          label: classes.label,
                          visibilityToggle: classes.visibilityToggle,
                        }}
                        visibilityToggleButtonProps={{ 'aria-label': 'Toggle password visibility' }}
                      />
                      <Group justify="space-between">
                        <Checkbox
                          label="Remember me"
                          size="sm"
                          checked={data.rememberMe}
                          onChange={(e) => setData('rememberMe', e.currentTarget.checked)}
                        />
                        <Anchor href={newPasswordResetPath({ email: prefillEmail ?? data.email })} size="sm">
                          Forgot password?
                        </Anchor>
                      </Group>
                      <Button
                        type="submit"
                        fullWidth
                        size="lg"
                        loading={processing}
                        classNames={{ root: classes.submitButton }}
                      >
                        {processing ? 'Signing in...' : 'Sign in'}
                      </Button>
                    </Stack>
                  </form>
                )}

                <Stack gap="sm">
                  {acceptedMethods.includes('google') && <GoogleLoginButton />}
                  {acceptedMethods.includes('microsoft') && <MicrosoftLoginButton />}
                  <PasswordlessOptions email={data.email} methods={acceptedMethods} />
                </Stack>

                {canCreateWorkspace && (
                  <>
                    <Divider label="New here?" labelPosition="center" color="var(--app-border-default)" />
                    <Button
                      component="a"
                      href={newWorkspacePath({ email: address })}
                      variant="outline"
                      fullWidth
                      size="md"
                    >
                      Create a workspace for {address.split('@')[1]}
                    </Button>
                  </>
                )}
              </>
            )}
          </Stack>,
        )}
      </PageShell>
    );
  }

  // Step one: the address, and the methods that identify a person without it.
  return (
    <PageShell variant="centered">
      <Head title="Sign in — Aixle Flow" />
      {card(
        <>
          <form onSubmit={identify}>
            <Stack gap="xs">
              {emailField}
              <Text size="xs" c="dimmed" className={classes.subtitle}>
                Your address decides which workspace you land in, and how it lets you in.
              </Text>
              <Button type="submit" fullWidth size="lg" mt="sm" classNames={{ root: classes.submitButton }}>
                Continue
              </Button>
            </Stack>
          </form>

          <Divider label="or" labelPosition="center" my="lg" color="var(--app-border-default)" />

          <Stack gap="sm">
            {providers.includes('google') && <GoogleLoginButton />}
            {providers.includes('microsoft') && <MicrosoftLoginButton />}
            <PasswordlessOptions email={data.email} methods={passwordless.filter((m) => m === 'passkey')} />
          </Stack>
        </>,
      )}
    </PageShell>
  );
};

export default LoginPage;
