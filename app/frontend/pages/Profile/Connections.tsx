import { Head, router, usePage } from '@inertiajs/react';
import { Avatar, Badge, Button, Card, Checkbox, Group, Stack, Switch, Table, Text, Title } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconBrandBitbucket, IconBrandGithub, IconBrandGitlab, IconBrandGoogle } from '@tabler/icons-react';
import { useState } from 'react';

import type { ActAsConsent, UserConnection } from '@/types/generated';
import { AuthLayout } from 'layouts/AuthLayout';

import { apiMutate } from 'shared/lib/apiFetch';
import { formatDateTime } from 'shared/lib/formatDate';
import { postNavigate } from 'shared/lib/postNavigate';
import {
  oauthAuthorizePath,
  profileConnectionActAsConsentPath,
  profileConnectionPath,
  profileConnectionsPath,
} from 'shared/routes';
import { type SharedProps } from 'shared/ui';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { ProfileTabs } from './ProfileTabs';

type Provider = 'github' | 'gitlab' | 'bitbucket' | 'google';

interface GooglePreset {
  key: string;
  label: string;
  description: string;
  writes: boolean;
}

interface GoogleUse {
  at: string;
  projectName: string;
  workflowName: string | null;
  stepName: string | null;
  runId: number | null;
  sessionId: number;
}

interface GoogleCardProps {
  presets: GooglePreset[];
  grantedPresets: string[];
  grantedScopes: string[];
  recentUse: GoogleUse[];
}

interface PageProps {
  /** Whether each provider's accounts can be connected here (Google: in the current company). */
  available: Record<Provider, boolean>;
  connections: Record<Provider, UserConnection | null>;
  consents: Record<Provider, ActAsConsent[]>;
  google: GoogleCardProps;
  [key: string]: unknown;
}

type Switchable = 'inOwnTasks' | 'inOthersTasks';

const PROVIDERS: Provider[] = ['github', 'gitlab', 'bitbucket', 'google'];

const OWN_TASKS_ONLY: Provider[] = ['google'];

const WRITE_BADGES: Record<string, string> = { mail_write: 'Can send mail', calendar_write: 'Can change events' };

const PROVIDER_INFO: Record<
  Provider,
  {
    name: string;
    icon: typeof IconBrandGithub;
    pitch: string;
    notConfigured: string;
    disconnectNote: string;
    consentWarning?: string;
    consentIntro?: string;
  }
> = {
  github: {
    name: 'GitHub',
    icon: IconBrandGithub,
    pitch: 'Let agents push and open pull requests as you.',
    notConfigured:
      "This installation has not configured the GitHub App's client id and secret, so accounts cannot be connected.",
    disconnectNote:
      'Agents can no longer act as you on GitHub, and the permissions you set for each project are removed.',
  },
  gitlab: {
    name: 'GitLab',
    icon: IconBrandGitlab,
    pitch: 'Let agents push and open merge requests as you.',
    notConfigured:
      "This installation has not configured GitLab's OAuth app (client id and secret), so accounts cannot be connected.",
    disconnectNote:
      'Agents can no longer act as you on GitLab, and the permissions you set for each project are removed.',
    consentWarning:
      "A token handed out in a project can do anything you can on GitLab, not only in that project's repositories.",
  },
  bitbucket: {
    name: 'Bitbucket',
    icon: IconBrandBitbucket,
    pitch: 'Let agents push and open pull requests as you.',
    notConfigured:
      "This installation has not configured Bitbucket's OAuth client (client id and secret), so accounts cannot be connected.",
    disconnectNote:
      'Agents can no longer act as you on Bitbucket, and the permissions you set for each project are removed. Bitbucket cannot revoke the grant from here: it stays listed in your Atlassian account until you remove it there, and a token already handed out works until it expires, at most two hours.',
    consentWarning:
      "A token handed out in a project can do anything you can on Bitbucket, not only in that project's repositories. Commits are made with your primary confirmed Bitbucket email address, which anyone who can read the repository's history can see.",
  },
  google: {
    name: 'Google',
    icon: IconBrandGoogle,
    pitch: 'Let agents read your mail, calendar and meetings in your own tasks.',
    notConfigured:
      'Your company has not set up Google Workspace yet. A company admin does that in Company settings → Google Workspace.',
    disconnectNote:
      'Agents can no longer use your Google account, the access Flow holds is revoked at Google, and the permissions you set for each project are removed.',
    consentIntro: 'Decide per project. It is off until you turn it on.',
    consentWarning:
      "Turning this on in a project lets agents in runs that are yours use your Google account. A run can be yours without you starting it: someone assigned you the card, or a project owner pointed a trigger at you. The project's writers write those steps.",
  },
};

function ProviderCard({
  provider,
  available,
  connection: account,
  userId,
}: {
  provider: Provider;
  available: boolean;
  connection: UserConnection | null;
  userId: number | undefined;
}) {
  const info = PROVIDER_INFO[provider];
  const Icon = info.icon;
  const [connecting, setConnecting] = useState(false);

  const connect = () => {
    if (userId === undefined) return;
    setConnecting(true);
    // The connect hands the browser over to the provider, so it is a top-level POST.
    postNavigate(oauthAuthorizePath(provider), {
      owner_type: 'User',
      owner_id: String(userId),
      return_to: profileConnectionsPath(),
    });
  };

  const confirmDisconnect = () =>
    modals.openConfirmModal({
      title: `Disconnect ${info.name}`,
      children: <Text size="sm">{info.disconnectNote}</Text>,
      labels: { confirm: 'Disconnect', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(profileConnectionPath(provider)),
    });

  return (
    <Card p={24}>
      <Group justify="space-between" wrap="nowrap">
        <Group gap="md" wrap="nowrap">
          {account?.avatarUrl ? <Avatar src={account.avatarUrl} radius="xl" /> : <Icon size={32} />}
          <div>
            <Title order={4}>{info.name}</Title>
            <Text fz={14} c="dimmed">
              {account?.login ? `${account.name ?? account.login} (@${account.login})` : info.pitch}
            </Text>
          </div>
        </Group>
        <Group gap="sm" wrap="nowrap">
          {account && (
            <StatusBadge tone={account.status === 'connected' ? 'success' : 'warning'}>
              {account.status === 'connected' ? 'Connected' : 'Needs reconnect'}
            </StatusBadge>
          )}
          {available && account?.status !== 'connected' && (
            <Button size="compact-sm" loading={connecting} onClick={connect}>
              {account ? `Reconnect ${info.name}` : `Connect ${info.name}`}
            </Button>
          )}
          {account && (
            <Button
              size="compact-sm"
              variant="default"
              color="red"
              aria-label={`Disconnect ${info.name}`}
              onClick={confirmDisconnect}
            >
              Disconnect
            </Button>
          )}
        </Group>
      </Group>
      {!available && (
        <Text fz={13} c="dimmed" mt="md">
          {info.notConfigured}
        </Text>
      )}
    </Card>
  );
}

function GooglePresetPicker({
  presets,
  granted,
  submitLabel,
  onCancel,
  userId,
}: {
  presets: GooglePreset[];
  granted: string[];
  submitLabel: string;
  onCancel?: () => void;
  userId: number | undefined;
}) {
  const [picked, setPicked] = useState<string[]>(() =>
    presets.filter((preset) => granted.includes(preset.key) || !preset.writes).map((preset) => preset.key),
  );
  const [connecting, setConnecting] = useState(false);
  const addsNothing = picked.every((key) => granted.includes(key));

  const toggle = (key: string, checked: boolean) =>
    setPicked((current) => (checked ? [...current, key] : current.filter((item) => item !== key)));

  const connect = () => {
    if (userId === undefined) return;
    setConnecting(true);
    postNavigate(oauthAuthorizePath('google'), {
      owner_type: 'User',
      owner_id: String(userId),
      return_to: profileConnectionsPath(),
      'presets[]': picked,
    });
  };

  return (
    <Stack gap="sm" mt="md">
      <Text fz={14}>Choose what agents may do with your Google account. Your company decides what is offered.</Text>
      {presets.map((preset) => (
        <Checkbox
          key={preset.key}
          checked={picked.includes(preset.key)}
          disabled={granted.includes(preset.key)}
          onChange={(event) => toggle(preset.key, event.currentTarget.checked)}
          label={
            <Group gap="xs">
              <span>{preset.label}</span>
              {preset.writes && (
                <Badge size="xs" color="orange" variant="light">
                  {WRITE_BADGES[preset.key] ?? 'Writes'}
                </Badge>
              )}
            </Group>
          }
          description={preset.description}
        />
      ))}
      <Group gap="sm">
        <Button size="compact-sm" loading={connecting} disabled={addsNothing} onClick={connect}>
          {submitLabel}
        </Button>
        {onCancel && (
          <Button size="compact-sm" variant="default" onClick={onCancel}>
            Cancel
          </Button>
        )}
      </Group>
    </Stack>
  );
}

function GoogleCard({
  available,
  connection: account,
  google,
  userId,
}: {
  available: boolean;
  connection: UserConnection | null;
  google: GoogleCardProps;
  userId: number | undefined;
}) {
  const info = PROVIDER_INFO.google;
  const [adding, setAdding] = useState(false);
  const connected = account?.status === 'connected';
  const grantedLabels = google.presets
    .filter((preset) => google.grantedPresets.includes(preset.key))
    .map((preset) => preset.label);
  const granted = grantedLabels.length > 0 ? grantedLabels : google.grantedScopes;

  const confirmDisconnect = () =>
    modals.openConfirmModal({
      title: 'Disconnect Google',
      children: <Text size="sm">{info.disconnectNote}</Text>,
      labels: { confirm: 'Disconnect', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(profileConnectionPath('google')),
    });

  return (
    <Card p={24}>
      <Group justify="space-between" wrap="nowrap">
        <Group gap="md" wrap="nowrap">
          <IconBrandGoogle size={32} />
          <div>
            <Title order={4}>{info.name}</Title>
            <Text fz={14} c="dimmed">
              {account?.login ?? info.pitch}
            </Text>
          </div>
        </Group>
        <Group gap="sm" wrap="nowrap">
          {account && (
            <StatusBadge tone={connected ? 'success' : 'warning'}>
              {connected ? 'Connected' : 'Needs reconnect'}
            </StatusBadge>
          )}
          {available && connected && !adding && (
            <Button size="compact-sm" variant="default" onClick={() => setAdding(true)}>
              Add permissions
            </Button>
          )}
          {account && (
            <Button
              size="compact-sm"
              variant="default"
              color="red"
              aria-label="Disconnect Google"
              onClick={confirmDisconnect}
            >
              Disconnect
            </Button>
          )}
        </Group>
      </Group>
      {account && granted.length > 0 && (
        <Text fz={14} mt="md">
          Agents may: {granted.join(', ')}
        </Text>
      )}
      {available && !connected && (
        <GooglePresetPicker
          presets={google.presets}
          granted={[]}
          submitLabel={account ? 'Reconnect Google' : 'Connect Google'}
          userId={userId}
        />
      )}
      {available && connected && adding && (
        <GooglePresetPicker
          presets={google.presets}
          granted={google.grantedPresets}
          submitLabel="Continue to Google"
          onCancel={() => setAdding(false)}
          userId={userId}
        />
      )}
      {!available && (
        <Text fz={13} c="dimmed" mt="md">
          {info.notConfigured}
        </Text>
      )}
    </Card>
  );
}

function GoogleRecentUseCard({ uses }: { uses: GoogleUse[] }) {
  return (
    <Card p={24}>
      <Title order={4} mb={4}>
        Recent use of your Google account
      </Title>
      <Text fz={14} c="dimmed" mb="md">
        Every time an agent took a token for your Google account.
      </Text>
      {uses.length === 0 ? (
        <Text fz={14}>No agent has used your Google account yet.</Text>
      ) : (
        <Table>
          <Table.Thead>
            <Table.Tr>
              <Table.Th>When</Table.Th>
              <Table.Th>Project</Table.Th>
              <Table.Th>Workflow</Table.Th>
              <Table.Th>Step</Table.Th>
              <Table.Th>Run</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {uses.map((use) => (
              <Table.Tr key={`${use.sessionId}-${use.at}`}>
                <Table.Td>{formatDateTime(use.at)}</Table.Td>
                <Table.Td>{use.projectName}</Table.Td>
                <Table.Td>{use.workflowName ?? '—'}</Table.Td>
                <Table.Td>{use.stepName ?? '—'}</Table.Td>
                <Table.Td>{use.runId ? `#${use.runId}` : '—'}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      )}
    </Card>
  );
}

function ConsentsCard({ provider, consents }: { provider: Provider; consents: ActAsConsent[] }) {
  const info = PROVIDER_INFO[provider];
  const [saving, setSaving] = useState<string | null>(null);
  const fields: Switchable[] = OWN_TASKS_ONLY.includes(provider) ? ['inOwnTasks'] : ['inOwnTasks', 'inOthersTasks'];

  const change = async (consent: ActAsConsent, field: Switchable, value: boolean) => {
    setSaving(`${consent.projectId}:${field}`);
    const saved = await apiMutate(profileConnectionActAsConsentPath(provider, consent.projectId), {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ [field]: value }),
    });
    setSaving(null);
    if (saved) router.reload({ only: ['consents'] });
  };

  return (
    <Card p={24}>
      <Title order={4} mb={4}>
        What agents may do as you on {info.name}
      </Title>
      <Text fz={14} c="dimmed" mb="md">
        {info.consentIntro ?? 'Decide per project. Both are off until you turn them on.'}
      </Text>
      {info.consentWarning && (
        <Text fz={14} mb="md">
          {info.consentWarning}
        </Text>
      )}
      {consents.length === 0 ? (
        <Text fz={14}>You have no projects in this company yet.</Text>
      ) : (
        <Table>
          <Table.Thead>
            <Table.Tr>
              <Table.Th>Project</Table.Th>
              <Table.Th>In my tasks</Table.Th>
              {fields.includes('inOthersTasks') && <Table.Th>In tasks that aren&apos;t mine</Table.Th>}
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {consents.map((consent) => (
              <Table.Tr key={consent.projectId}>
                <Table.Td>{consent.projectName}</Table.Td>
                {fields.map((field) => (
                  <Table.Td key={field}>
                    <Switch
                      aria-label={`${info.name}: ${field === 'inOwnTasks' ? 'In my tasks' : "In tasks that aren't mine"} — ${consent.projectName}`}
                      checked={consent[field]}
                      disabled={saving === `${consent.projectId}:${field}`}
                      onChange={(event) => change(consent, field, event.currentTarget.checked)}
                    />
                  </Table.Td>
                ))}
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      )}
    </Card>
  );
}

export default function Connections({ available, connections, consents, google }: PageProps) {
  const { currentUser } = usePage<SharedProps>().props;

  return (
    <AuthLayout>
      <Stack gap="lg">
        <Head title="Connected accounts" />
        <ProfileTabs active="connections" />
        {PROVIDERS.map((provider) =>
          provider === 'google' ? (
            <GoogleCard
              key={provider}
              available={available.google}
              connection={connections.google}
              google={google}
              userId={currentUser?.id}
            />
          ) : (
            <ProviderCard
              key={provider}
              provider={provider}
              available={available[provider]}
              connection={connections[provider]}
              userId={currentUser?.id}
            />
          ),
        )}
        {PROVIDERS.filter((provider) => connections[provider]).map((provider) => (
          <ConsentsCard key={provider} provider={provider} consents={consents[provider]} />
        ))}
        {connections.google && <GoogleRecentUseCard uses={google.recentUse} />}
      </Stack>
    </AuthLayout>
  );
}
