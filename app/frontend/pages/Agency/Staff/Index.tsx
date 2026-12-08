import { router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Alert,
  Badge,
  Button,
  Group,
  Menu,
  MultiSelect,
  Radio,
  Select,
  Stack,
  Table,
  Text,
  TextInput,
} from '@mantine/core';
import { useForm } from '@mantine/form';
import { modals } from '@mantine/modals';
import {
  IconDotsVertical,
  IconMailForward,
  IconPencil,
  IconPlus,
  IconSend,
  IconTrash,
  IconUsers,
} from '@tabler/icons-react';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { useEffect, useState } from 'react';
import { z } from 'zod';

import { AgencyLayout, type AgencyPageProps } from 'layouts/AgencyLayout';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { agencyStaffIndexPath, agencyStaffPath, resendAgencyStaffPath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

type AgencyRole = 'admin' | 'member';
type ClientRole = 'viewer' | 'employee' | 'admin';

export interface StaffMember {
  id: number;
  userId: number;
  name: string;
  email: string;
  role: AgencyRole;
  clientRole: ClientRole;
  allClients: boolean;
  state: 'invited' | 'active';
  invitationExpired: boolean;
  companyIds: number[];
  isSelf: boolean;
}

export interface AgencyClient {
  id: number;
  name: string;
}

type Props = AgencyPageProps & {
  staff: StaffMember[];
  clients: AgencyClient[];
};

const AGENCY_ROLE_OPTIONS: { value: AgencyRole; label: string }[] = [
  { value: 'member', label: 'Member' },
  { value: 'admin', label: 'Admin' },
];

const CLIENT_ROLE_OPTIONS: { value: ClientRole; label: string }[] = [
  { value: 'viewer', label: 'Viewer' },
  { value: 'employee', label: 'Employee' },
  { value: 'admin', label: 'Admin' },
];

const AGENCY_ROLE_LABELS: Record<AgencyRole, string> = { admin: 'Admin', member: 'Member' };
const CLIENT_ROLE_LABELS: Record<ClientRole, string> = { viewer: 'Viewer', employee: 'Employee', admin: 'Admin' };

const schema = z.object({
  email: z.string().trim().email('Enter an email address'),
  role: z.enum(['member', 'admin']),
  clientRole: z.enum(['viewer', 'employee', 'admin']),
  scope: z.enum(['all', 'chosen']),
  companyIds: z.array(z.string()),
});

type FormValues = z.infer<typeof schema>;

const EMPTY_VALUES: FormValues = { email: '', role: 'member', clientRole: 'employee', scope: 'chosen', companyIds: [] };

const valuesFor = (member: StaffMember): FormValues => ({
  email: member.email,
  role: member.role,
  clientRole: member.clientRole,
  scope: member.allClients ? 'all' : 'chosen',
  companyIds: member.companyIds.map(String),
});

const message = (value: unknown) => (Array.isArray(value) ? value.join(' ') : String(value));

const FIELD_ERRORS: Record<string, keyof FormValues> = {
  email: 'email',
  role: 'role',
  clientRole: 'clientRole',
  allClients: 'scope',
  companyIds: 'companyIds',
};

interface StaffDrawerProps {
  opened: boolean;
  member: StaffMember | null;
  clients: AgencyClient[];
  agencySlug: string;
  onClose: () => void;
}

function StaffDrawer({ opened, member, clients, agencySlug, onClose }: StaffDrawerProps) {
  const [saving, setSaving] = useState(false);
  const [otherErrors, setOtherErrors] = useState<string[]>([]);
  const form = useForm<FormValues>({
    validate: zodResolver(schema),
    initialValues: EMPTY_VALUES,
  });

  useEffect(() => {
    if (!opened) return;
    form.setInitialValues(member ? valuesFor(member) : EMPTY_VALUES);
    form.reset();
    setOtherErrors([]);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened, member]);

  const requestClose = useUnsavedChanges({ opened, dirty: form.isDirty(), saving, onClose });

  const showServerErrors = (errors: Record<string, unknown>) => {
    const fieldErrors: Partial<Record<keyof FormValues, string>> = {};
    const rest: string[] = [];
    Object.entries(errors).forEach(([key, value]) => {
      const field = FIELD_ERRORS[key];
      if (field) fieldErrors[field] = message(value);
      else rest.push(message(value));
    });
    form.setErrors(fieldErrors);
    setOtherErrors(rest);
  };

  const submit = (values: FormValues) => {
    const allClients = values.scope === 'all';
    const companyIds = values.companyIds.map(Number);
    const options = {
      preserveScroll: true,
      onSuccess: () => onClose(),
      onError: (errors: Record<string, unknown>) => showServerErrors(errors),
      onFinish: () => setSaving(false),
    };
    setOtherErrors([]);
    setSaving(true);
    if (member) {
      router.patch(
        agencyStaffPath(agencySlug, member.id),
        {
          role: values.role,
          client_role: values.clientRole,
          all_clients: allClients,
          ...(allClients ? {} : { company_ids: companyIds }),
        },
        options,
      );
    } else {
      router.post(
        agencyStaffIndexPath(agencySlug),
        {
          email: values.email.trim(),
          role: values.role,
          client_role: values.clientRole,
          all_clients: allClients,
          company_ids: allClients ? [] : companyIds,
        },
        options,
      );
    }
  };

  const formId = 'agency-staff-form';

  return (
    <ResourceDrawer
      opened={opened}
      onClose={requestClose}
      title={member ? `Edit ${member.name}` : 'Invite to the staff'}
      footer={
        <Button
          type="submit"
          form={formId}
          fullWidth
          loading={saving}
          leftSection={member ? undefined : <IconSend size={16} />}
        >
          {member ? 'Save' : 'Send invitation'}
        </Button>
      }
    >
      <form id={formId} onSubmit={form.onSubmit(submit)}>
        <Stack gap="md">
          {otherErrors.length > 0 && (
            <Alert color="red" variant="light">
              {otherErrors.join(' ')}
            </Alert>
          )}
          {!member && (
            <TextInput
              label="Email"
              description="They get a link to join the agency's staff."
              placeholder="name@agency.com"
              withAsterisk
              {...form.getInputProps('email')}
            />
          )}
          <Select
            label="Role in the agency"
            description="Admins manage the staff, propose workspaces and publish templates."
            data={AGENCY_ROLE_OPTIONS}
            allowDeselect={false}
            {...form.getInputProps('role')}
          />
          <Select
            label="Role in clients"
            description="The role they hold in every client they work in."
            data={CLIENT_ROLE_OPTIONS}
            allowDeselect={false}
            {...form.getInputProps('clientRole')}
          />
          <Radio.Group label="Clients" {...form.getInputProps('scope')}>
            <Stack gap="xs" mt="xs">
              <Radio value="all" label="All clients, including the ones the agency gets later" />
              <Radio value="chosen" label="Only the clients chosen below" />
            </Stack>
          </Radio.Group>
          {form.values.scope === 'chosen' && (
            <MultiSelect
              label="Chosen clients"
              description={
                clients.length === 0 ? 'The agency has no clients yet.' : 'Leave empty to give them none for now.'
              }
              placeholder={form.values.companyIds.length === 0 ? 'Add clients…' : undefined}
              data={clients.map((client) => ({ value: String(client.id), label: client.name }))}
              searchable
              clearable
              disabled={clients.length === 0}
              nothingFoundMessage="No clients match"
              {...form.getInputProps('companyIds')}
            />
          )}
        </Stack>
      </form>
    </ResourceDrawer>
  );
}

function ClientsCell({ member, clientNames }: { member: StaffMember; clientNames: Map<number, string> }) {
  if (member.allClients) {
    return (
      <Badge size="sm" variant="light">
        All clients
      </Badge>
    );
  }
  const names = member.companyIds.flatMap((id) => clientNames.get(id) ?? []);
  if (names.length === 0) {
    return (
      <Text size="sm" c="dimmed">
        None yet
      </Text>
    );
  }
  const shown = names.slice(0, 3).join(', ');
  return (
    <Text size="sm" title={names.join(', ')}>
      {names.length > 3 ? `${shown} and ${names.length - 3} more` : shown}
    </Text>
  );
}

function StateCell({ member }: { member: StaffMember }) {
  if (member.state === 'active') return <StatusBadge tone="success">Active</StatusBadge>;
  if (member.invitationExpired) return <StatusBadge tone="warning">Invitation expired</StatusBadge>;
  return <StatusBadge tone="info">Invited</StatusBadge>;
}

function StaffIndex() {
  const { agency, staff, clients } = usePage<Props>().props;
  const [drawer, setDrawer] = useState<{ opened: boolean; member: StaffMember | null }>({
    opened: false,
    member: null,
  });
  const clientNames = new Map(clients.map((client) => [client.id, client.name]));

  const resend = (member: StaffMember) =>
    router.post(resendAgencyStaffPath(agency.slug, member.id), {}, { preserveScroll: true });

  const remove = (member: StaffMember) =>
    modals.openConfirmModal({
      title: 'Remove from the staff',
      children: (
        <Text size="sm">
          Remove <b>{member.name}</b> from {agency.name}? They lose every client they work in through the agency.
        </Text>
      ),
      labels: { confirm: 'Remove', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(agencyStaffPath(agency.slug, member.id), { preserveScroll: true }),
    });

  return (
    <AgencyLayout section="staff">
      <PageHeader
        title="Staff"
        subtitle="The agency's people: their role here, which clients they work in and the role they hold there."
        actions={
          agency.canManage ? (
            <Button leftSection={<IconPlus size={16} />} onClick={() => setDrawer({ opened: true, member: null })}>
              Invite
            </Button>
          ) : undefined
        }
      />

      {staff.length === 0 ? (
        <EmptyState icon={<IconUsers size={22} />} title="Nobody on the staff yet" />
      ) : (
        <ResourceTableShell minWidth={860}>
          <Table highlightOnHover>
            <Table.Thead style={{ backgroundColor: 'var(--app-bg-deep)' }}>
              <Table.Tr>
                <ResourceTh>Person</ResourceTh>
                <ResourceTh>Agency role</ResourceTh>
                <ResourceTh>Role in clients</ResourceTh>
                <ResourceTh>Clients</ResourceTh>
                <ResourceTh>Status</ResourceTh>
                {agency.canManage && (
                  <ResourceTh align="right" w={140}>
                    Actions
                  </ResourceTh>
                )}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {staff.map((member) => (
                <Table.Tr key={member.id}>
                  <Table.Td>
                    <Group gap={7} wrap="nowrap">
                      <Text size="sm" fw={500}>
                        {member.name}
                      </Text>
                      {member.isSelf && (
                        <Badge size="xs" variant="default">
                          You
                        </Badge>
                      )}
                    </Group>
                    <Text size="xs" c="dimmed">
                      {member.email}
                    </Text>
                  </Table.Td>
                  <Table.Td>
                    <Text size="sm">{AGENCY_ROLE_LABELS[member.role]}</Text>
                  </Table.Td>
                  <Table.Td>
                    <Text size="sm">{CLIENT_ROLE_LABELS[member.clientRole]}</Text>
                  </Table.Td>
                  <Table.Td>
                    <ClientsCell member={member} clientNames={clientNames} />
                  </Table.Td>
                  <Table.Td>
                    <StateCell member={member} />
                  </Table.Td>
                  {agency.canManage && (
                    <Table.Td>
                      <Group gap={4} justify="flex-end" wrap="nowrap">
                        {member.state === 'invited' && (
                          <Button
                            variant="subtle"
                            size="compact-xs"
                            leftSection={<IconMailForward size={14} />}
                            aria-label={`Resend invitation to ${member.name}`}
                            onClick={() => resend(member)}
                          >
                            Resend
                          </Button>
                        )}
                        <Menu position="bottom-end" withArrow>
                          <Menu.Target>
                            <ActionIcon variant="subtle" size="sm" aria-label={`Actions for ${member.name}`}>
                              <IconDotsVertical size={16} />
                            </ActionIcon>
                          </Menu.Target>
                          <Menu.Dropdown>
                            <Menu.Item
                              leftSection={<IconPencil size={14} />}
                              onClick={() => setDrawer({ opened: true, member })}
                            >
                              Edit
                            </Menu.Item>
                            {!member.isSelf && (
                              <Menu.Item
                                color="red"
                                leftSection={<IconTrash size={14} />}
                                onClick={() => remove(member)}
                              >
                                Remove
                              </Menu.Item>
                            )}
                          </Menu.Dropdown>
                        </Menu>
                      </Group>
                    </Table.Td>
                  )}
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </ResourceTableShell>
      )}

      {agency.canManage && (
        <StaffDrawer
          opened={drawer.opened}
          member={drawer.member}
          clients={clients}
          agencySlug={agency.slug}
          onClose={() => setDrawer((current) => ({ ...current, opened: false }))}
        />
      )}
    </AgencyLayout>
  );
}

export default StaffIndex;
