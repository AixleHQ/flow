import { router, usePage } from '@inertiajs/react';
import {
  Alert,
  Button,
  Checkbox,
  Group,
  Modal,
  ScrollArea,
  Select,
  Stack,
  Table,
  Text,
  Textarea,
  TextInput,
} from '@mantine/core';
import { useForm } from '@mantine/form';
import { modals } from '@mantine/modals';
import { IconTemplate, IconUpload } from '@tabler/icons-react';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { useEffect, useState } from 'react';
import { z } from 'zod';

import { AgencyLayout, type AgencyPageProps } from 'layouts/AgencyLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { agencyTemplatePath, agencyTemplatesPath, installAgencyTemplatesPath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';

export interface AgencyTemplate {
  id: number;
  name: string;
  summary: string | null;
  version: number;
  updatedAt: string;
  installed: { companyId: number; version: number }[];
}

interface AgencyClient {
  id: number;
  name: string;
}

interface PublishableProject {
  id: number;
  name: string;
  companyName: string;
}

type Props = AgencyPageProps & {
  templates: AgencyTemplate[];
  clients: AgencyClient[];
  projects: PublishableProject[];
};

const publishSchema = z.object({
  projectId: z.string().min(1, 'Choose a project'),
  name: z.string().trim().min(1, 'Name the template'),
  summary: z.string(),
});

type PublishValues = z.infer<typeof publishSchema>;

const EMPTY_PUBLISH: PublishValues = { projectId: '', name: '', summary: '' };

const message = (value: unknown) => (Array.isArray(value) ? value.join(' ') : String(value));

const projectOptions = (projects: PublishableProject[]) => {
  const groups = new Map<string, { value: string; label: string }[]>();
  projects.forEach((project) => {
    const items = groups.get(project.companyName) ?? [];
    items.push({ value: String(project.id), label: project.name });
    groups.set(project.companyName, items);
  });
  return [...groups].map(([group, items]) => ({ group, items }));
};

function PublishDrawer({
  opened,
  projects,
  agencySlug,
  onClose,
}: {
  opened: boolean;
  projects: PublishableProject[];
  agencySlug: string;
  onClose: () => void;
}) {
  const [saving, setSaving] = useState(false);
  const [otherErrors, setOtherErrors] = useState<string[]>([]);
  const form = useForm<PublishValues>({ validate: zodResolver(publishSchema), initialValues: EMPTY_PUBLISH });

  useEffect(() => {
    if (!opened) return;
    form.setInitialValues(EMPTY_PUBLISH);
    form.reset();
    setOtherErrors([]);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const requestClose = useUnsavedChanges({ opened, dirty: form.isDirty(), saving, onClose });

  const chooseProject = (value: string | null) => {
    form.setFieldValue('projectId', value ?? '');
    const project = projects.find((candidate) => String(candidate.id) === value);
    if (project && !form.values.name.trim()) form.setFieldValue('name', project.name);
  };

  const submit = (values: PublishValues) => {
    setSaving(true);
    setOtherErrors([]);
    router.post(
      agencyTemplatesPath(agencySlug),
      { project_id: Number(values.projectId), name: values.name.trim(), summary: values.summary.trim() },
      {
        preserveScroll: true,
        onSuccess: () => onClose(),
        onError: (errors: Record<string, unknown>) => {
          const { projectId, name, ...rest } = errors;
          form.setErrors({
            ...(projectId ? { projectId: message(projectId) } : {}),
            ...(name ? { name: message(name) } : {}),
          });
          setOtherErrors(Object.values(rest).map(message));
        },
        onFinish: () => setSaving(false),
      },
    );
  };

  return (
    <ResourceDrawer
      opened={opened}
      onClose={requestClose}
      title="Publish a project"
      footer={
        <Button type="submit" form="agency-publish-form" fullWidth loading={saving}>
          Publish
        </Button>
      }
    >
      <form id="agency-publish-form" onSubmit={form.onSubmit(submit)}>
        <Stack gap="md">
          <Text size="sm" c="var(--app-text-secondary)">
            The project becomes a template only the agency&apos;s people see. Publishing under a name already in the
            catalog adds a new version of it.
          </Text>
          {otherErrors.length > 0 && (
            <Alert color="red" variant="light">
              {otherErrors.join(' ')}
            </Alert>
          )}
          <Select
            label="Project"
            description="One of your projects in a client or in the agency's own workspaces."
            placeholder="Choose a project"
            data={projectOptions(projects)}
            searchable
            withAsterisk
            nothingFoundMessage="No projects match"
            {...form.getInputProps('projectId')}
            onChange={chooseProject}
          />
          <TextInput label="Template name" withAsterisk {...form.getInputProps('name')} />
          <Textarea label="Summary" autosize minRows={2} {...form.getInputProps('summary')} />
        </Stack>
      </form>
    </ResourceDrawer>
  );
}

interface Installing {
  template: AgencyTemplate;
  outdatedOnly: boolean;
}

const outdatedClientIds = (template: AgencyTemplate) =>
  template.installed.filter((row) => row.version < template.version).map((row) => row.companyId);

const plural = (count: number) => `${count} client${count === 1 ? '' : 's'}`;

function InstallModal({
  installing,
  clients,
  agencySlug,
  onClose,
}: {
  installing: Installing | null;
  clients: AgencyClient[];
  agencySlug: string;
  onClose: () => void;
}) {
  const [chosen, setChosen] = useState<string[]>([]);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (installing) setChosen(installing.outdatedOnly ? outdatedClientIds(installing.template).map(String) : []);
  }, [installing]);

  if (!installing) return null;
  const { template } = installing;

  const installedVersion = new Map(template.installed.map((row) => [row.companyId, row.version]));
  const current = (id: number) => installedVersion.get(id) === template.version;
  const selectable = clients.filter((client) => !current(client.id));
  const toUpdate = chosen.filter((id) => installedVersion.has(Number(id))).length;
  const toInstall = chosen.length - toUpdate;
  let action = toInstall > 0 ? `Install in ${plural(toInstall)}` : '';
  if (toUpdate > 0) action = action ? `${action} and update ${plural(toUpdate)}` : `Update ${plural(toUpdate)}`;

  const install = () => {
    setSaving(true);
    router.post(
      installAgencyTemplatesPath(agencySlug),
      { template_id: template.id, company_ids: chosen.map(Number) },
      { preserveScroll: true, onSuccess: () => onClose(), onFinish: () => setSaving(false) },
    );
  };

  return (
    <Modal opened onClose={onClose} title={`Install ${template.name} v${template.version}`} size="lg">
      <Stack gap="md">
        <Text size="sm" c="var(--app-text-secondary)">
          A client without it gets a new project named {template.name}, created as you under that client&apos;s own
          rules. A client on an older version has its project updated: agents, skills, tools and workflows of the same
          name take this version, what it adds is created, and the client&apos;s triggers stay as they are.
        </Text>
        {clients.length === 0 ? (
          <Text size="sm" c="dimmed">
            The agency has no clients yet.
          </Text>
        ) : (
          <>
            <Group gap="xs">
              <Button variant="subtle" size="compact-sm" onClick={() => setChosen(selectable.map((c) => String(c.id)))}>
                Select all
              </Button>
              <Button variant="subtle" size="compact-sm" onClick={() => setChosen([])}>
                Clear
              </Button>
            </Group>
            <ScrollArea.Autosize mah={360}>
              <Checkbox.Group label="Clients" value={chosen} onChange={setChosen}>
                <Stack gap="xs" mt="xs">
                  {clients.map((client) => {
                    const version = installedVersion.get(client.id);
                    let description = 'Not installed';
                    if (version === template.version) description = `v${version} installed, current`;
                    else if (version) description = `v${version} installed, updates to v${template.version}`;
                    return (
                      <Checkbox
                        key={client.id}
                        value={String(client.id)}
                        label={client.name}
                        description={description}
                        disabled={current(client.id)}
                      />
                    );
                  })}
                </Stack>
              </Checkbox.Group>
            </ScrollArea.Autosize>
          </>
        )}
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            Cancel
          </Button>
          <Button onClick={install} loading={saving} disabled={chosen.length === 0}>
            {action || 'Install'}
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}

function InstalledCell({ template, clientCount }: { template: AgencyTemplate; clientCount: number }) {
  const behind = template.installed.filter((row) => row.version < template.version).length;
  return (
    <>
      <Text size="sm">
        {template.installed.length} of {clientCount} client{clientCount === 1 ? '' : 's'}
      </Text>
      {behind > 0 && (
        <Text size="xs" c="var(--app-warning-fg)">
          {behind} on an older version
        </Text>
      )}
    </>
  );
}

function TemplatesIndex() {
  const { agency, templates, clients, projects } = usePage<Props>().props;
  const [publishing, setPublishing] = useState(false);
  const [installing, setInstalling] = useState<Installing | null>(null);

  const withdraw = (template: AgencyTemplate) =>
    modals.openConfirmModal({
      title: `Withdraw ${template.name}`,
      children: (
        <Text size="sm">
          It leaves the agency&apos;s catalog. Projects already installed from it in clients stay as they are.
        </Text>
      ),
      labels: { confirm: 'Withdraw', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(agencyTemplatePath(agency.slug, template.id), { preserveScroll: true }),
    });

  return (
    <AgencyLayout section="templates">
      <PageHeader
        title="Templates"
        subtitle="Projects the agency built, published for its own people only, and installed in many clients at once."
        actions={
          agency.canManage ? (
            <Button
              leftSection={<IconUpload size={16} />}
              onClick={() => setPublishing(true)}
              disabled={projects.length === 0}
            >
              Publish a project
            </Button>
          ) : undefined
        }
      />

      {templates.length === 0 ? (
        <EmptyState
          icon={<IconTemplate size={22} />}
          title="No templates yet"
          description={
            agency.canManage
              ? 'Publish a project you built in one client, then install it in the others.'
              : 'An admin of the agency publishes them.'
          }
        />
      ) : (
        <ResourceTableShell>
          <Table highlightOnHover>
            <Table.Thead style={{ backgroundColor: 'var(--app-bg-deep)' }}>
              <Table.Tr>
                <ResourceTh>Template</ResourceTh>
                <ResourceTh>Version</ResourceTh>
                <ResourceTh>Published</ResourceTh>
                <ResourceTh>Installed in</ResourceTh>
                <ResourceTh align="right" w={200}>
                  Actions
                </ResourceTh>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {templates.map((template) => (
                <Table.Tr key={template.id}>
                  <Table.Td>
                    <Text size="sm" fw={500}>
                      {template.name}
                    </Text>
                    {template.summary && (
                      <Text size="xs" c="dimmed" lineClamp={2}>
                        {template.summary}
                      </Text>
                    )}
                  </Table.Td>
                  <Table.Td>
                    <Text size="sm">v{template.version}</Text>
                  </Table.Td>
                  <Table.Td>
                    <Text size="sm">{formatDateMedium(template.updatedAt)}</Text>
                  </Table.Td>
                  <Table.Td>
                    <InstalledCell template={template} clientCount={clients.length} />
                  </Table.Td>
                  <Table.Td>
                    {agency.canManage && (
                      <Group gap="xs" justify="flex-end" wrap="nowrap">
                        <Button
                          size="xs"
                          variant="light"
                          aria-label={`Install ${template.name}`}
                          onClick={() => setInstalling({ template, outdatedOnly: false })}
                        >
                          Install
                        </Button>
                        {outdatedClientIds(template).length > 0 && (
                          <Button
                            size="xs"
                            variant="light"
                            aria-label={`Update ${template.name}`}
                            onClick={() => setInstalling({ template, outdatedOnly: true })}
                          >
                            Update
                          </Button>
                        )}
                        <Button
                          size="xs"
                          variant="subtle"
                          color="red"
                          aria-label={`Withdraw ${template.name}`}
                          onClick={() => withdraw(template)}
                        >
                          Withdraw
                        </Button>
                      </Group>
                    )}
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </ResourceTableShell>
      )}

      {agency.canManage && (
        <PublishDrawer
          opened={publishing}
          projects={projects}
          agencySlug={agency.slug}
          onClose={() => setPublishing(false)}
        />
      )}
      <InstallModal
        installing={installing}
        clients={clients}
        agencySlug={agency.slug}
        onClose={() => setInstalling(null)}
      />
    </AgencyLayout>
  );
}

export default TemplatesIndex;
