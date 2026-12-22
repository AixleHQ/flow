import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  Alert,
  Box,
  Button,
  Group,
  Modal,
  Select,
  Stack,
  Switch,
  Table,
  Text,
  Textarea,
  TextInput,
} from '@mantine/core';
import { IconAlertCircle, IconBrowser, IconPlus } from '@tabler/icons-react';
import { useState } from 'react';

import type { Page, Project } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { companyProjectPagePath, companyProjectPagesPath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { dayAfter, expiryParam } from './pageExpiry';
import { PageExpiryInput } from './PageExpiryInput';
import { chatStatus, pageState, SETUP_STEP_HINT, type SetupStep, stepOptions } from './pageStatus';

interface Props extends SharedProps {
  project: Project;
  pages: Page[];
  available: boolean;
  unavailableReason: string | null;
  steps?: SetupStep[];
  expiryDays: number;
}

interface NewPageForm {
  title: string;
  brief: string;
  setupStepId: string | null;
  chatEnabled: boolean;
  expiryDay: string | null;
}

const emptyForm = (expiryDays: number): NewPageForm => ({
  title: '',
  brief: '',
  setupStepId: null,
  chatEnabled: false,
  expiryDay: dayAfter(expiryDays),
});

function NewPageModal({
  opened,
  onClose,
  projectId,
  steps,
  expiryDays,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  steps: SetupStep[];
  expiryDays: number;
}) {
  const [form, setForm] = useState<NewPageForm>(() => emptyForm(expiryDays));
  const [saving, setSaving] = useState(false);

  const close = () => {
    setForm(emptyForm(expiryDays));
    onClose();
  };

  const create = () => {
    if (!form.title.trim()) return;
    setSaving(true);
    router.post(
      companyProjectPagesPath(projectId),
      {
        title: form.title.trim(),
        brief: form.brief.trim(),
        setup_step_id: form.setupStepId ? Number(form.setupStepId) : null,
        chat_enabled: form.chatEnabled,
        expires_at: expiryParam(form.expiryDay),
      },
      { onSuccess: close, onFinish: () => setSaving(false) },
    );
  };

  return (
    <Modal opened={opened} onClose={close} title="New page" size="lg">
      <Stack gap="md">
        <TextInput
          label="Title"
          required
          value={form.title}
          onChange={(event) => {
            const title = event.currentTarget.value;
            setForm((f) => ({ ...f, title }));
          }}
        />
        <Textarea
          label="Brief"
          description="What the page is for and who its visitors are. The page agent reads it."
          autosize
          minRows={3}
          maxRows={8}
          value={form.brief}
          onChange={(event) => {
            const brief = event.currentTarget.value;
            setForm((f) => ({ ...f, brief }));
          }}
        />
        <Select
          label="Setup step"
          description={SETUP_STEP_HINT}
          placeholder={steps.length ? 'No step' : 'No workflow steps in this project'}
          data={stepOptions(steps)}
          value={form.setupStepId}
          onChange={(setupStepId) => setForm((f) => ({ ...f, setupStepId }))}
          searchable
          clearable
          disabled={steps.length === 0}
        />
        <Switch
          label="Turn chat on"
          description="The first message starts the agent. It runs as you."
          checked={form.chatEnabled}
          onChange={(event) => {
            const chatEnabled = event.currentTarget.checked;
            setForm((f) => ({ ...f, chatEnabled }));
          }}
        />
        <PageExpiryInput
          value={form.expiryDay}
          onChange={(expiryDay) => setForm((f) => ({ ...f, expiryDay }))}
          defaultDays={expiryDays}
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={close}>
            Cancel
          </Button>
          <Button onClick={create} loading={saving} disabled={!form.title.trim()}>
            Create page
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}

const PagesPage = () => {
  const { project, pages, available, unavailableReason, steps, expiryDays } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const [creating, setCreating] = useState(false);

  return (
    <>
      <Head title={`Pages — ${project.name}`} />
      <Box>
        <PageHeader
          title="Pages"
          subtitle="HTML pages served on the pages domain, behind a password or in Flow only. With chat on, a page agent answers visitors and redraws the page."
          actions={
            canExecute && (
              <Button leftSection={<IconPlus size={16} />} onClick={() => setCreating(true)} disabled={!available}>
                New page
              </Button>
            )
          }
        />

        {!available && (
          <Alert icon={<IconAlertCircle size={16} />} color="yellow" title="Pages are not available" mb="md">
            {unavailableReason ?? 'Pages are off on this installation.'}
          </Alert>
        )}

        {pages.length === 0 ? (
          <Box
            style={{
              border: '1px solid var(--app-border-default)',
              borderRadius: 'var(--mantine-radius-md)',
              backgroundColor: 'var(--app-bg-paper)',
            }}
          >
            <EmptyState
              icon={<IconBrowser size={22} />}
              title="No pages yet"
              description="Create one here, or let a workflow step publish one with the page_create tool."
            />
          </Box>
        ) : (
          <ResourceTableShell minWidth={820}>
            <Table verticalSpacing="sm" highlightOnHover>
              <Table.Thead>
                <Table.Tr>
                  <ResourceTh>Page</ResourceTh>
                  <ResourceTh>Chat</ResourceTh>
                  <ResourceTh>Runs as</ResourceTh>
                  <ResourceTh>Version</ResourceTh>
                  <ResourceTh>Expires</ResourceTh>
                  <ResourceTh>State</ResourceTh>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {pages.map((page) => {
                  const chat = chatStatus(page);
                  const state = pageState(page);
                  return (
                    <Table.Tr key={page.id}>
                      <Table.Td>
                        <Stack gap={2}>
                          <Text
                            component={Link}
                            href={companyProjectPagePath(project.id, page.id)}
                            size="sm"
                            fw={600}
                            c="var(--app-text-primary)"
                          >
                            {page.title}
                          </Text>
                          {page.setupStepName && (
                            <Text size="xs" c="dimmed">
                              {page.setupStepName}
                            </Text>
                          )}
                          {!page.passwordAccess && (
                            <Text size="xs" c="dimmed">
                              Opens in Flow only
                            </Text>
                          )}
                          {page.sharedWithCompany && (
                            <Text size="xs" c="dimmed">
                              Shared with the company
                            </Text>
                          )}
                        </Stack>
                      </Table.Td>
                      <Table.Td>
                        <StatusBadge tone={chat.tone}>{chat.label}</StatusBadge>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.ownerName ?? '—'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.latestVersion > 0 ? `v${page.latestVersion}` : '—'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.expiresAt ? formatDateMedium(page.expiresAt) : 'Never'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <StatusBadge tone={state.tone}>{state.label}</StatusBadge>
                      </Table.Td>
                    </Table.Tr>
                  );
                })}
              </Table.Tbody>
            </Table>
          </ResourceTableShell>
        )}

        <NewPageModal
          opened={creating}
          onClose={() => setCreating(false)}
          projectId={project.id}
          steps={steps ?? []}
          expiryDays={expiryDays}
        />
      </Box>
    </>
  );
};

setPageLayout(PagesPage, persistentProjectLayout);

export default PagesPage;
