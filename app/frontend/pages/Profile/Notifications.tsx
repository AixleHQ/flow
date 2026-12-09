import { Head, router } from '@inertiajs/react';
import { Badge, Button, Card, Checkbox, Group, Select, Stack, Switch, Text, Title } from '@mantine/core';
import { IconBellOff } from '@tabler/icons-react';

import { AuthLayout } from 'layouts/AuthLayout';

import {
  profileNotificationCompanyMutePath,
  profileNotificationCompanyMutesPath,
  profileNotificationMutePath,
  profileNotificationMutesPath,
  profileNotificationsPath,
  resetProfileNotificationsPath,
} from 'shared/routes';

import { ProfileTabs } from './ProfileTabs';

interface Variant {
  key: string;
  label: string | null;
  default: boolean;
  enabled: boolean;
}

interface SettingRow {
  key: string;
  label: string;
  description: string | null;
  passesMute: boolean;
  adminsOnly: boolean;
  variants: Variant[];
}

interface Category {
  key: string;
  label: string;
  rows: SettingRow[];
}

interface ProjectOption {
  id: number;
  name: string;
  companyName: string;
}

interface CompanyOption {
  id: number;
  name: string;
}

interface Settings {
  categories: Category[];
  mutedProjects: ProjectOption[];
  mutableProjects: ProjectOption[];
  mutedCompanies: CompanyOption[];
  mutableCompanies: CompanyOption[];
  digest: boolean;
  customized: boolean;
}

interface PageProps {
  settings: Settings;
  [key: string]: unknown;
}

function save(kind: string, enabled: boolean) {
  router.patch(
    profileNotificationsPath(),
    { kinds: { [kind]: enabled } },
    { preserveScroll: true, preserveState: true },
  );
}

function SettingControl({ row }: { row: SettingRow }) {
  if (row.variants.length === 1) {
    const variant = row.variants[0];
    return (
      <Switch
        checked={variant.enabled}
        onChange={(event) => save(variant.key, event.currentTarget.checked)}
        aria-label={row.label}
      />
    );
  }

  return (
    <Stack gap={6}>
      {row.variants.map((variant) => (
        <Checkbox
          key={variant.key}
          size="xs"
          label={variant.label}
          checked={variant.enabled}
          onChange={(event) => save(variant.key, event.currentTarget.checked)}
        />
      ))}
    </Stack>
  );
}

function CategoryCard({ category }: { category: Category }) {
  return (
    <Card withBorder padding="lg">
      <Title order={4} mb="sm">
        {category.label}
      </Title>
      <Stack gap="md">
        {category.rows.map((row) => (
          <Group key={row.key} justify="space-between" align="flex-start" wrap="nowrap" gap="lg">
            <Stack gap={2}>
              <Group gap={6}>
                <Text size="sm" fw={500}>
                  {row.label}
                </Text>
                {row.adminsOnly && (
                  <Badge size="xs" variant="light" color="gray">
                    Admins
                  </Badge>
                )}
              </Group>
              {row.description && (
                <Text size="xs" c="var(--app-text-tertiary)">
                  {row.description}
                </Text>
              )}
              {row.passesMute && (
                <Text size="xs" c="var(--app-text-tertiary)">
                  Sent from muted projects and workspaces too.
                </Text>
              )}
            </Stack>
            <SettingControl row={row} />
          </Group>
        ))}
      </Stack>
    </Card>
  );
}

function MutedProjectsCard({ muted, mutable }: { muted: ProjectOption[]; mutable: ProjectOption[] }) {
  return (
    <Card withBorder padding="lg">
      <Title order={4} mb={4}>
        Muted projects
      </Title>
      <Text size="sm" c="var(--app-text-secondary)" mb="md">
        Nothing from a muted project reaches your Inbox, except a step waiting for your decision.
      </Text>
      <Stack gap="xs">
        {muted.length === 0 && (
          <Text size="sm" c="var(--app-text-tertiary)">
            No muted projects.
          </Text>
        )}
        {muted.map((project) => (
          <Group key={project.id} justify="space-between">
            <Group gap={8}>
              <IconBellOff size={14} aria-hidden="true" />
              <Text size="sm">{project.name}</Text>
              <Text size="xs" c="var(--app-text-tertiary)">
                {project.companyName}
              </Text>
            </Group>
            <Button
              size="xs"
              variant="subtle"
              onClick={() => router.delete(profileNotificationMutePath(project.id), { preserveScroll: true })}
            >
              Unmute
            </Button>
          </Group>
        ))}
        {mutable.length > 0 && (
          <Select
            mt="xs"
            size="xs"
            maw={320}
            searchable
            placeholder="Mute a project…"
            aria-label="Mute a project"
            value={null}
            data={mutable.map((project) => ({
              value: String(project.id),
              label: `${project.name} · ${project.companyName}`,
            }))}
            onChange={(value) => {
              if (value) router.post(profileNotificationMutesPath(), { project_id: value }, { preserveScroll: true });
            }}
          />
        )}
      </Stack>
    </Card>
  );
}

function MutedCompaniesCard({ muted, mutable }: { muted: CompanyOption[]; mutable: CompanyOption[] }) {
  return (
    <Card withBorder padding="lg">
      <Title order={4} mb={4}>
        Muted workspaces
      </Title>
      <Text size="sm" c="var(--app-text-secondary)" mb="md">
        Nothing from a muted workspace reaches your Inbox, except a step waiting for your decision.
      </Text>
      <Stack gap="xs">
        {muted.length === 0 && (
          <Text size="sm" c="var(--app-text-tertiary)">
            No muted workspaces.
          </Text>
        )}
        {muted.map((company) => (
          <Group key={company.id} justify="space-between">
            <Group gap={8}>
              <IconBellOff size={14} aria-hidden="true" />
              <Text size="sm">{company.name}</Text>
            </Group>
            <Button
              size="xs"
              variant="subtle"
              aria-label={`Unmute ${company.name}`}
              onClick={() => router.delete(profileNotificationCompanyMutePath(company.id), { preserveScroll: true })}
            >
              Unmute
            </Button>
          </Group>
        ))}
        {mutable.length > 0 && (
          <Select
            mt="xs"
            size="xs"
            maw={320}
            searchable
            placeholder="Mute a workspace…"
            aria-label="Mute a workspace"
            value={null}
            data={mutable.map((company) => ({ value: String(company.id), label: company.name }))}
            onChange={(value) => {
              if (value) {
                router.post(profileNotificationCompanyMutesPath(), { company_id: value }, { preserveScroll: true });
              }
            }}
          />
        )}
      </Stack>
    </Card>
  );
}

function DigestCard({ enabled }: { enabled: boolean }) {
  return (
    <Card withBorder padding="lg">
      <Group justify="space-between" align="flex-start" wrap="nowrap" gap="lg">
        <Stack gap={2}>
          <Text size="sm" fw={500}>
            Daily digest email
          </Text>
          <Text size="xs" c="var(--app-text-tertiary)">
            One email a day with what reached your Inbox unread since the last one.
          </Text>
        </Stack>
        <Switch
          checked={enabled}
          aria-label="Daily digest email"
          onChange={(event) =>
            router.patch(
              profileNotificationsPath(),
              { digest: event.currentTarget.checked },
              { preserveScroll: true, preserveState: true },
            )
          }
        />
      </Group>
    </Card>
  );
}

export default function ProfileNotifications({ settings }: PageProps) {
  const companies = settings.mutedCompanies.length + settings.mutableCompanies.length;

  return (
    <AuthLayout>
      <Stack gap="lg">
        <Head title="Notifications" />
        <ProfileTabs active="notifications" />
        <Group justify="space-between" align="flex-start">
          <Text size="sm" c="var(--app-text-secondary)" maw={640}>
            Choose what reaches your Inbox. Emails you already get from Flow keep coming as before.
          </Text>
          {settings.customized && (
            <Button
              size="xs"
              variant="default"
              onClick={() => router.post(resetProfileNotificationsPath(), {}, { preserveScroll: true })}
            >
              Reset to defaults
            </Button>
          )}
        </Group>
        {settings.categories.map((category) => (
          <CategoryCard key={category.key} category={category} />
        ))}
        <MutedProjectsCard muted={settings.mutedProjects} mutable={settings.mutableProjects} />
        {companies > 1 && <MutedCompaniesCard muted={settings.mutedCompanies} mutable={settings.mutableCompanies} />}
        <DigestCard enabled={settings.digest} />
      </Stack>
    </AuthLayout>
  );
}
