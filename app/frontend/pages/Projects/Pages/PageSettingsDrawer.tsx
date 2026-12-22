import { Link, router } from '@inertiajs/react';
import {
  Alert,
  Anchor,
  Button,
  CopyButton,
  Divider,
  Group,
  NumberInput,
  PasswordInput,
  Select,
  Stack,
  Switch,
  Text,
  Textarea,
  TextInput,
  Title,
} from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconExternalLink, IconKey, IconRefresh } from '@tabler/icons-react';
import { useState, type ReactNode } from 'react';

import type { Page } from '@/types/generated';

import { ApiError } from 'shared/lib/apiFetch';
import {
  chatCompanyProjectPagePath,
  companyProjectPagePath,
  companyProjectSessionPath,
  companyProjectWorkflowPath,
  resetCompanyProjectPagePath,
} from 'shared/routes';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';

import { expiryDay, expiryParam, isExpired } from './pageExpiry';
import { PageExpiryInput } from './PageExpiryInput';
import { MIN_PASSWORD_LENGTH, type PagePassword, type PasswordChange, requestPagePassword } from './pagePassword';
import { SETUP_STEP_HINT, type SetupStep, stepOptions } from './pageStatus';

export interface PageReach {
  tools: string[];
  skills: string[];
  mcpServers: string[];
  repositories: string[];
  configItems: string[];
  assets: string[];
  pages: string[];
}

const REACH_GROUPS: [keyof PageReach, string][] = [
  ['tools', 'Tools'],
  ['skills', 'Skills'],
  ['mcpServers', 'Connectors'],
  ['repositories', 'Repositories'],
  ['configItems', 'Secrets and variables'],
  ['assets', 'Assets'],
  ['pages', 'Pages'],
];

interface SettingsForm {
  title: string;
  brief: string;
  setupStepId: string | null;
  suspendAfterMinutes: number | string;
}

const formFrom = (page: Page): SettingsForm => ({
  title: page.title,
  brief: page.brief ?? '',
  setupStepId: page.setupStepId ? String(page.setupStepId) : null,
  suspendAfterMinutes: page.suspendAfterMinutes ?? '',
});

const visit = { preserveScroll: true, preserveState: true } as const;

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Stack gap="sm" component="section" aria-label={title}>
      <Title order={3} size="h5">
        {title}
      </Title>
      {children}
    </Stack>
  );
}

function PasswordSection({ projectId, page }: { projectId: number; page: Page }) {
  const setAccess = (passwordAccess: boolean) =>
    router.patch(companyProjectPagePath(projectId, page.id), { password_access: passwordAccess }, visit);

  const closeAccess = () =>
    modals.openConfirmModal({
      title: 'Stop opening with a password',
      children: (
        <Text size="sm">
          The password, every link with it and every browser that used it lose access for good. The page opens in Flow
          only. A tab already open can keep the page for up to 4 hours.
        </Text>
      ),
      labels: { confirm: 'Turn off', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => setAccess(false),
    });

  return (
    <Section title="Password">
      <Text size="sm" c="dimmed">
        {page.passwordAccess
          ? 'Visitors open the page with its password. Project members open it here without one.'
          : 'The page opens in Flow only, for people signed in who can open this project. If it is shown to the company, its members can read it too.'}
      </Text>
      <Switch
        label="Open with a password"
        checked={page.passwordAccess}
        onChange={(event) => (event.currentTarget.checked ? setAccess(true) : closeAccess())}
      />
      {page.passwordAccess && <PasswordControls projectId={projectId} page={page} />}
    </Section>
  );
}

function PasswordControls({ projectId, page }: { projectId: number; page: Page }) {
  const [secret, setSecret] = useState<PagePassword | null>(null);
  const [newPassword, setNewPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const call = async (change?: PasswordChange) => {
    setBusy(true);
    setError(null);
    try {
      setSecret(await requestPagePassword(projectId, page.id, change));
      if (change?.op === 'set') setNewPassword('');
    } catch (e) {
      setError(e instanceof ApiError ? e.message : 'The password could not be loaded');
    } finally {
      setBusy(false);
    }
  };

  const regenerate = () =>
    modals.openConfirmModal({
      title: 'Regenerate the password',
      children: (
        <Text size="sm">
          Every link and every browser that has the current password loses access. Share the new link with whoever
          should keep it.
        </Text>
      ),
      labels: { confirm: 'Regenerate', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => call({ op: 'regenerate' }),
    });

  const tooShort = newPassword.length > 0 && newPassword.length < MIN_PASSWORD_LENGTH;

  return (
    <>
      {secret && (
        <Stack gap="xs">
          <Group gap="xs" wrap="nowrap">
            <TextInput label="Password" value={secret.password} readOnly style={{ flex: 1 }} />
            <CopyButton value={secret.password}>
              {({ copied, copy }) => (
                <Button variant="default" mt={24} onClick={copy}>
                  {copied ? 'Copied' : 'Copy'}
                </Button>
              )}
            </CopyButton>
          </Group>
          <Group gap="xs" wrap="nowrap">
            <TextInput label="Link with password" value={secret.link} readOnly style={{ flex: 1 }} />
            <CopyButton value={secret.link}>
              {({ copied, copy }) => (
                <Button variant="default" mt={24} onClick={copy}>
                  {copied ? 'Copied' : 'Copy'}
                </Button>
              )}
            </CopyButton>
          </Group>
        </Stack>
      )}
      <Group gap="xs">
        {!secret && (
          <Button variant="default" leftSection={<IconKey size={14} />} onClick={() => call()} loading={busy}>
            Show password
          </Button>
        )}
        <Button variant="default" leftSection={<IconRefresh size={14} />} onClick={regenerate} disabled={busy}>
          Regenerate
        </Button>
      </Group>
      <Group gap="xs" align="flex-end" wrap="nowrap">
        <PasswordInput
          label="Set a password"
          description={`At least ${MIN_PASSWORD_LENGTH} characters`}
          value={newPassword}
          onChange={(event) => setNewPassword(event.currentTarget.value)}
          error={tooShort ? `At least ${MIN_PASSWORD_LENGTH} characters` : undefined}
          style={{ flex: 1 }}
        />
        <Button
          variant="default"
          onClick={() => call({ op: 'set', password: newPassword })}
          disabled={busy || newPassword.length < MIN_PASSWORD_LENGTH}
          mb={tooShort ? 22 : 0}
        >
          Set
        </Button>
      </Group>
      {error && (
        <Text size="sm" c="var(--app-danger-fg)">
          {error}
        </Text>
      )}
    </>
  );
}

function ReachSection({ reach, passwordAccess }: { reach: PageReach | null; passwordAccess: boolean }) {
  const groups = reach ? REACH_GROUPS.filter(([key]) => reach[key].length > 0) : [];
  return (
    <Section title="What visitors can reach">
      {reach === null ? (
        <Text size="sm" c="dimmed">
          The page has no owner to run its agent as.
        </Text>
      ) : (
        <>
          <Text size="sm">
            {passwordAccess ? 'Everyone with the password' : 'Every member who writes in the chat'} can get anything
            these can read, and can make the agent use anything that writes.
          </Text>
          {groups.length === 0 ? (
            <Text size="sm" c="dimmed">
              The agent gets no tools, skills, connectors, repositories, secrets, assets or pages.
            </Text>
          ) : (
            <Stack gap={4}>
              {groups.map(([key, label]) => (
                <Text key={key} size="sm">
                  <Text span fw={600}>
                    {label}:
                  </Text>{' '}
                  {reach[key].join(', ')}
                </Text>
              ))}
            </Stack>
          )}
        </>
      )}
    </Section>
  );
}

export function PageSettingsDrawer({
  opened,
  onClose,
  projectId,
  page,
  steps,
  reach,
  canEdit,
  expiryDays,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  page: Page;
  steps: SetupStep[];
  reach: PageReach | null;
  canEdit: boolean;
  expiryDays: number;
}) {
  const [form, setForm] = useState<SettingsForm>(() => formFrom(page));
  const [formFor, setFormFor] = useState(opened);
  const [saving, setSaving] = useState(false);

  if (opened !== formFor) {
    setFormFor(opened);
    if (opened) setForm(formFrom(page));
  }

  const set = <K extends keyof SettingsForm>(key: K, value: SettingsForm[K]) =>
    setForm((f) => ({ ...f, [key]: value }));

  const save = () => {
    if (!form.title.trim()) return;
    setSaving(true);
    router.patch(
      companyProjectPagePath(projectId, page.id),
      {
        title: form.title.trim(),
        brief: form.brief.trim(),
        setup_step_id: form.setupStepId ? Number(form.setupStepId) : '',
        suspend_after_minutes: form.suspendAfterMinutes === '' ? '' : Number(form.suspendAfterMinutes),
      },
      { ...visit, onFinish: () => setSaving(false) },
    );
  };

  const toggleChat = (enabled: boolean) =>
    router.post(
      chatCompanyProjectPagePath(projectId, page.id),
      { enabled, setup_step_id: form.setupStepId ? Number(form.setupStepId) : null },
      visit,
    );

  const confirm = (title: string, body: string, label: string, onConfirm: () => void) =>
    modals.openConfirmModal({
      title,
      children: <Text size="sm">{body}</Text>,
      labels: { confirm: label, cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm,
    });

  return (
    <ResourceDrawer opened={opened} onClose={onClose} title="Page settings">
      <Stack gap="xl">
        <Section title="Page">
          <TextInput
            label="Title"
            required
            value={form.title}
            disabled={!canEdit}
            onChange={(event) => set('title', event.currentTarget.value)}
          />
          <Textarea
            label="Brief"
            description="What the page is for and who its visitors are"
            autosize
            minRows={3}
            maxRows={10}
            value={form.brief}
            disabled={!canEdit}
            onChange={(event) => set('brief', event.currentTarget.value)}
          />
          <Select
            label="Setup step"
            description={SETUP_STEP_HINT}
            placeholder="No step"
            data={stepOptions(steps)}
            value={form.setupStepId}
            onChange={(value) => set('setupStepId', value)}
            searchable
            clearable
            disabled={!canEdit}
          />
          {page.setupWorkflowId && (
            <Anchor component={Link} href={companyProjectWorkflowPath(projectId, page.setupWorkflowId)} size="sm">
              Open {page.setupStepName ?? 'the step'} in the workflow editor
            </Anchor>
          )}
          <NumberInput
            label="Suspend after (minutes)"
            description="From the session's start or its last wake, 15 to 1380. Empty means 23 hours."
            placeholder="1380"
            min={15}
            max={1380}
            allowDecimal={false}
            value={form.suspendAfterMinutes}
            disabled={!canEdit}
            onChange={(value) => set('suspendAfterMinutes', value)}
          />
          {canEdit && (
            <Group justify="flex-end">
              <Button onClick={save} loading={saving} disabled={!form.title.trim()}>
                Save
              </Button>
            </Group>
          )}
        </Section>

        <Divider />

        <Section title="Company">
          <Switch
            label="Show to everyone in the company"
            checked={page.sharedWithCompany}
            disabled={!canEdit}
            onChange={(event) =>
              router.patch(
                companyProjectPagePath(projectId, page.id),
                { shared_with_company: event.currentTarget.checked },
                visit,
              )
            }
          />
          <Text size="sm" c="dimmed">
            The page is listed under Pages for every member of the company. They open it on the pages domain without the
            password, to read only: chat and reviews stay with this project. People from a partner agency do not see it.
          </Text>
        </Section>

        <Divider />

        <Section title="Chat">
          <Switch
            label={page.chatEnabled ? 'Chat is on' : 'Chat is off'}
            checked={page.chatEnabled}
            disabled={!canEdit}
            onChange={(event) => toggleChat(event.currentTarget.checked)}
          />
          <Alert color="gray" variant="light">
            <Stack gap={6}>
              <Text size="sm">
                Turning chat on makes the page agent run as you, on your agent credential. While its session runs it
                holds one of your workers. It suspends after 23 hours, or sooner if you set it.
              </Text>
              <Text size="sm">
                Chat is shared memory: everyone{' '}
                {page.passwordAccess ? 'with the password' : 'who can open the page in Flow'} sees the whole
                conversation, and the agent remembers what was said earlier. Reset starts a clean conversation.
              </Text>
            </Stack>
          </Alert>
          {page.currentSessionId && (
            <Anchor component={Link} href={companyProjectSessionPath(projectId, page.currentSessionId)} size="sm">
              <Group gap={4}>
                Watch session #{page.currentSessionId}
                <IconExternalLink size={14} />
              </Group>
            </Anchor>
          )}
        </Section>

        <Divider />

        <ReachSection reach={reach} passwordAccess={page.passwordAccess} />

        {canEdit && (
          <>
            <Divider />
            <PasswordSection projectId={projectId} page={page} />
            <Divider />
            <Section title="Lifetime">
              {isExpired(page.expiresAt) && (
                <Text size="sm">This page has expired. Pick a later day and it is served again.</Text>
              )}
              <PageExpiryInput
                value={expiryDay(page.expiresAt)}
                onChange={(day) =>
                  router.patch(companyProjectPagePath(projectId, page.id), { expires_at: expiryParam(day) }, visit)
                }
                defaultDays={expiryDays}
              />
              <Group gap="xs">
                <Button
                  variant="default"
                  onClick={() =>
                    confirm(
                      'Reset the conversation',
                      'The agent starts a clean conversation. The current transcript is archived and visitors no longer see it.',
                      'Reset',
                      () => router.post(resetCompanyProjectPagePath(projectId, page.id), {}, visit),
                    )
                  }
                >
                  Reset conversation
                </Button>
                {page.state === 'enabled' ? (
                  <Button
                    color="red"
                    variant="light"
                    onClick={() =>
                      confirm(
                        'Disable the page',
                        'The pages domain stops serving it and its agent stops. You can turn it back on here.',
                        'Disable',
                        () => router.delete(companyProjectPagePath(projectId, page.id)),
                      )
                    }
                  >
                    Disable
                  </Button>
                ) : (
                  <Button
                    variant="default"
                    onClick={() =>
                      router.patch(companyProjectPagePath(projectId, page.id), { state: 'enabled' }, visit)
                    }
                  >
                    Turn back on
                  </Button>
                )}
              </Group>
            </Section>
          </>
        )}
      </Stack>
    </ResourceDrawer>
  );
}
