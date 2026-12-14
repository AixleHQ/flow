import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Anchor,
  Avatar,
  Badge,
  Box,
  Button,
  Group,
  MultiSelect,
  Stack,
  Table,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconCrown, IconPlus, IconSearch, IconTrash, IconUsers } from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import type { Project, User } from '@/types/generated';

import { getInitials } from 'shared/lib/getInitials';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyProjectMembersPath, userPath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';
import { ResourceCount, ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { NO_OWNERSHIP_TRANSFER, type Ownership } from '../ownership';
import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';
import { TransferOwnershipModal } from '../TransferOwnershipModal';

interface Props {
  project: Project;
  members: User[];
  companyUsers: User[];
  ownerId: number;
  ownership?: Ownership;
}

const isPending = (user: User) => user.membershipState === 'invited';

const MembersPage = () => {
  const {
    project,
    members,
    companyUsers,
    ownerId,
    ownership = NO_OWNERSHIP_TRANSFER,
  } = usePage<{ props: Props }>().props as unknown as Props;
  const [transferTargetId, setTransferTargetId] = useState<number | null>(null);
  const transferableIds = new Set(ownership.candidates.map((c) => c.id));
  const owner = members.find((m) => m.id === ownerId);
  const [addOpen, setAddOpen] = useState(false);
  const [selectedUserIds, setSelectedUserIds] = useState<string[]>([]);
  const [loading, setLoading] = useState(false);
  const [search, setSearch] = useState('');
  const basePath = companyProjectMembersPath(project.id);

  const existingIds = new Set(members.map((m) => m.id));
  const availableUsers = companyUsers.filter((u) => !existingIds.has(u.id));

  const selectData = availableUsers.map((u) => ({
    value: String(u.id),
    label: `${u.name} (${u.email})`,
  }));
  const pendingIds = new Set(availableUsers.filter(isPending).map((u) => String(u.id)));

  const filtered = useMemo(() => {
    if (!search.trim()) return members;
    const q = search.toLowerCase();
    return members.filter((m) => m.name.toLowerCase().includes(q) || m.email.toLowerCase().includes(q));
  }, [members, search]);

  const allPicked = selectData.length > 0 && selectedUserIds.length === selectData.length;

  const handleClose = () => {
    setAddOpen(false);
    setSelectedUserIds([]);
  };
  const requestClose = useUnsavedChanges({
    opened: addOpen,
    dirty: selectedUserIds.length > 0,
    saving: loading,
    onClose: handleClose,
  });

  const handleAdd = () => {
    if (selectedUserIds.length === 0) return;
    setLoading(true);
    router.post(
      basePath,
      { collaborator: { userIds: selectedUserIds.map(Number) } },
      {
        preserveScroll: true,
        onFinish: () => setLoading(false),
        onSuccess: () => handleClose(),
      },
    );
  };

  const handleRemove = (user: User) => {
    modals.openConfirmModal({
      title: 'Remove collaborator',
      children: (
        <Text size="sm">
          Remove <b>{user.name}</b> from this project? They lose access to all project resources. This action cannot be
          undone.
        </Text>
      ),
      labels: { confirm: 'Remove', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(`${basePath}/${user.id}`, { preserveScroll: true }),
    });
  };

  return (
    <>
      <Head title={`Members — ${project.name}`} />
      <Box>
        <PageHeader
          title="Project Members"
          actions={
            <Tooltip
              label="A private project has no members besides its owner"
              disabled={project.visibility !== 'private'}
            >
              <Button
                leftSection={<IconPlus size={16} />}
                onClick={() => setAddOpen(true)}
                disabled={project.visibility === 'private'}
              >
                Add Collaborator
              </Button>
            </Tooltip>
          }
        />

        <Group mb="lg" gap="sm">
          <TextInput
            placeholder="Search by name or email…"
            aria-label="Search members"
            leftSection={<IconSearch size={16} />}
            value={search}
            onChange={(e) => setSearch(e.currentTarget.value)}
            w={260}
          />
          <ResourceCount>
            {filtered.length} member{filtered.length !== 1 ? 's' : ''}
          </ResourceCount>
        </Group>

        {filtered.length === 0 ? (
          <Box
            style={{
              border: '1px solid var(--app-border-default)',
              borderRadius: 'var(--mantine-radius-md)',
              backgroundColor: 'var(--app-bg-paper)',
            }}
          >
            <EmptyState
              icon={<IconUsers size={22} />}
              title={search ? 'No members match your search' : 'No members yet'}
            />
          </Box>
        ) : (
          <ResourceTableShell minWidth={480}>
            <Table highlightOnHover>
              <Table.Thead style={{ backgroundColor: 'var(--app-bg-deep)' }}>
                <Table.Tr>
                  <ResourceTh>User</ResourceTh>
                  <ResourceTh align="right" w={ownership.canTransfer ? 180 : 100}>
                    Actions
                  </ResourceTh>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {filtered.map((member) => {
                  const isOwner = member.id === ownerId;
                  return (
                    <Table.Tr key={member.id} style={{ height: 60 }}>
                      <Table.Td>
                        <Group gap="sm" wrap="nowrap">
                          <Avatar
                            size={32}
                            radius="xl"
                            styles={{
                              root: {
                                background: 'var(--app-bg-elevated)',
                                border: '1px solid var(--app-border-default)',
                                color: 'var(--app-text-secondary)',
                              },
                            }}
                          >
                            {getInitials(member.name || member.email)}
                          </Avatar>
                          <Box style={{ minWidth: 0 }}>
                            <Group gap={7} wrap="nowrap">
                              <Text
                                component={Link}
                                href={userPath(member.id)}
                                fw={500}
                                size="sm"
                                c="var(--app-text-primary)"
                                td="none"
                                style={{ textDecoration: 'none' }}
                              >
                                {member.name || member.email}
                              </Text>
                              {isPending(member) && <StatusBadge state="pending" size="sm" />}
                              {isOwner && (
                                <Badge
                                  size="sm"
                                  variant="default"
                                  leftSection={<IconCrown size={12} />}
                                  styles={{
                                    root: {
                                      color: 'var(--app-warning-fg)',
                                      background: 'var(--app-warning-bg)',
                                      borderColor: 'var(--app-warning-border)',
                                    },
                                  }}
                                >
                                  Owner
                                </Badge>
                              )}
                            </Group>
                            <Text size="xs" c="dimmed">
                              {isPending(member)
                                ? `${member.email} · joins when they accept the invitation`
                                : member.email}
                            </Text>
                          </Box>
                        </Group>
                      </Table.Td>
                      <Table.Td>
                        {!isOwner && (
                          <Group gap={4} justify="flex-end" wrap="nowrap">
                            {transferableIds.has(member.id) && (
                              <Button
                                variant="default"
                                size="compact-xs"
                                leftSection={<IconCrown size={12} />}
                                onClick={() => setTransferTargetId(member.id)}
                              >
                                Make owner
                              </Button>
                            )}
                            <Tooltip label="Remove">
                              <ActionIcon
                                aria-label={`Remove ${member.name || member.email}`}
                                variant="subtle"
                                size="sm"
                                color="red"
                                onClick={() => handleRemove(member)}
                              >
                                <IconTrash size={16} />
                              </ActionIcon>
                            </Tooltip>
                          </Group>
                        )}
                      </Table.Td>
                    </Table.Tr>
                  );
                })}
              </Table.Tbody>
            </Table>
          </ResourceTableShell>
        )}

        {transferTargetId != null && (
          <TransferOwnershipModal
            onClose={() => setTransferTargetId(null)}
            projectId={project.id}
            projectName={project.name}
            ownerName={owner ? owner.name || owner.email : ''}
            candidates={ownership.candidates}
            targetId={transferTargetId}
          />
        )}

        <ResourceDrawer
          opened={addOpen}
          onClose={requestClose}
          title="Add Collaborator"
          footer={
            <Button fullWidth onClick={handleAdd} loading={loading} disabled={selectedUserIds.length === 0}>
              {selectedUserIds.length > 1 ? `Add ${selectedUserIds.length} members` : 'Add'}
            </Button>
          }
        >
          <Stack gap={6}>
            <MultiSelect
              label="Select users"
              placeholder={selectedUserIds.length === 0 ? 'Choose company members…' : undefined}
              data={selectData}
              value={selectedUserIds}
              onChange={setSelectedUserIds}
              searchable
              clearable
              hidePickedOptions
              nothingFoundMessage="No users available"
              renderOption={({ option }) => (
                <Group gap="xs" justify="space-between" wrap="nowrap" w="100%">
                  <Text size="sm">{option.label}</Text>
                  {pendingIds.has(option.value) && <StatusBadge state="pending" size="sm" />}
                </Group>
              )}
              description={
                pendingIds.size > 0
                  ? 'People with a pending invitation can be added now and see the project once they accept.'
                  : undefined
              }
            />
            {selectData.length > 1 && !allPicked && (
              <Anchor
                component="button"
                type="button"
                size="sm"
                style={{ alignSelf: 'flex-start' }}
                onClick={() => setSelectedUserIds(selectData.map((option) => option.value))}
              >
                Select all ({selectData.length})
              </Anchor>
            )}
          </Stack>
        </ResourceDrawer>
      </Box>
    </>
  );
};

setPageLayout(MembersPage, persistentProjectLayout);

export default MembersPage;
