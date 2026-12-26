import { Link, router, usePage } from '@inertiajs/react';
import {
  ActionIcon,
  Avatar,
  Badge,
  Box,
  Button,
  Group,
  Menu,
  Select,
  Table,
  Text,
  TextInput,
  Tooltip,
} from '@mantine/core';
import { modals } from '@mantine/modals';
import {
  IconCrown,
  IconDotsVertical,
  IconEye,
  IconMailForward,
  IconPlus,
  IconSearch,
  IconShieldCheck,
  IconTrash,
  IconUserCheck,
  IconUserOff,
  IconUsers,
} from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import type { Member } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';
import { getInitials } from 'shared/lib/getInitials';
import { userPath } from 'shared/routes';
import type { SharedProps, UserRole } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceCount, ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { InviteMemberDrawer, type InviteProject } from './InviteMemberDrawer';
import { type MemberProject, MemberProjectsCell } from './MemberProjectsCell';
import type { ProjectHandover } from './projectHandover';
import { ProjectHandoverModal } from './ProjectHandoverModal';

/**
 * A row an agency keeps in this workspace (docs/design/agency-partners.md §6.3): the client sees it
 * but cannot change it.
 */
const isAgencyRow = (user: Member) => user.agencyId != null;

const isAdministering = (user: Member) => user.role === 'admin' || user.role === 'owner';

interface MembersContentProps {
  users: Member[];
  /** Keyed by user id. */
  memberProjects?: Record<string, MemberProject[]>;
  basePath: string;
  title: string;
  subtitle?: string;
  showRoleActions?: boolean;
  projectHandover?: ProjectHandover | null;
  inviteProjects?: InviteProject[];
}

// Revoked members are never rendered (the index excludes them).
// Owner and admin are the only roles with a colored tag, so role scans
// instantly without every role competing for attention.
const ROLE_TAG_STYLES: Record<UserRole, { color: string; background: string; borderColor: string }> = {
  owner: {
    color: 'var(--app-primary)',
    background: 'var(--app-action-selected)',
    borderColor: 'var(--app-primary)',
  },
  admin: {
    color: 'var(--app-warning-fg)',
    background: 'var(--app-warning-bg)',
    borderColor: 'var(--app-warning-border)',
  },
  super_admin: {
    color: 'var(--app-warning-fg)',
    background: 'var(--app-warning-bg)',
    borderColor: 'var(--app-warning-border)',
  },
  employee: {
    color: 'var(--app-text-secondary)',
    background: 'var(--app-action-hover)',
    borderColor: 'var(--app-border-default)',
  },
  viewer: { color: 'var(--app-info-fg)', background: 'var(--app-info-bg)', borderColor: 'var(--app-info-border)' },
};

const ROLE_LABELS: Record<UserRole, string> = {
  owner: 'Owner',
  super_admin: 'Super Admin',
  admin: 'Admin',
  employee: 'Employee',
  viewer: 'Viewer',
};

const ROLE_ICONS: Partial<Record<UserRole, typeof IconShieldCheck>> = {
  owner: IconCrown,
  admin: IconShieldCheck,
  super_admin: IconShieldCheck,
  viewer: IconEye,
};

export function RoleTag({ role }: { role: UserRole }) {
  const Icon = ROLE_ICONS[role];
  return (
    <Badge
      size="sm"
      variant="default"
      miw="max-content"
      styles={{ root: ROLE_TAG_STYLES[role] }}
      leftSection={Icon ? <Icon size={12} /> : undefined}
    >
      {ROLE_LABELS[role]}
    </Badge>
  );
}

const ROLE_FILTER_OPTIONS = [
  { value: 'all', label: 'All Roles' },
  { value: 'owner', label: 'Owners' },
  { value: 'admin', label: 'Admins' },
  { value: 'employee', label: 'Employees' },
  { value: 'viewer', label: 'Viewers' },
];

const STATUS_FILTER_OPTIONS = [
  { value: 'current', label: 'Active & Pending' },
  { value: 'active', label: 'Active' },
  { value: 'invited', label: 'Pending' },
  { value: 'suspended', label: 'Suspended' },
  { value: 'all', label: 'All Statuses' },
];

const matchesStatus = (user: Member, filter: string) => {
  if (filter === 'all') return true;
  if (filter === 'current') return user.state === 'active' || user.state === 'invited';
  return user.state === filter;
};

export function MemberStatusBadge({ member }: { member: Pick<Member, 'state' | 'invitationExpired'> }) {
  if (member.state !== 'invited') return <StatusBadge state={member.state} size="sm" miw="max-content" />;
  if (member.invitationExpired) {
    return (
      <StatusBadge tone="warning" size="sm" miw="max-content">
        Expired
      </StatusBadge>
    );
  }
  return <StatusBadge state="pending" size="sm" miw="max-content" />;
}

function PartnerBadge({ agencyName }: { agencyName?: string | null }) {
  return (
    <Tooltip label="The partner agency manages this person's access. Ask support to remove them." withArrow>
      <Badge size="xs" variant="light" color="gray">
        {agencyName ? `via ${agencyName}` : 'Partner'}
      </Badge>
    </Tooltip>
  );
}

export const MembersContent = ({
  users,
  memberProjects = {},
  basePath,
  title,
  subtitle,
  showRoleActions = true,
  projectHandover = null,
  inviteProjects = [],
}: MembersContentProps) => {
  const { currentUser, permissions } = usePage<SharedProps>().props;
  // Every control this page offers mutates membership, so the whole action surface hangs off one
  // permission. `permissions` is optional on SharedProps — absent means "not permitted", matching
  // what the server would answer. Read access to the page itself stays open by design.
  const canManageMembers = permissions?.canManageMembers ?? false;
  // Owners are the owners' own to change (MembersPolicy), so an admin gets no actions on their rows.
  const isOwner = permissions?.isOwner ?? false;
  const [search, setSearch] = useState('');
  const [roleFilter, setRoleFilter] = useState('all');
  const [statusFilter, setStatusFilter] = useState('current');
  const [inviteOpen, setInviteOpen] = useState(false);
  const [handoverFor, setHandoverFor] = useState<Member | null>(null);
  const [removing, setRemoving] = useState(false);

  const activeAdminCount = useMemo(
    () => users.filter((u) => isAdministering(u) && u.state === 'active' && !isAgencyRow(u)).length,
    [users],
  );
  const activeOwnerCount = useMemo(
    () => users.filter((u) => u.role === 'owner' && u.state === 'active').length,
    [users],
  );

  const isLastOwner = (user: Member) => user.role === 'owner' && user.state === 'active' && activeOwnerCount <= 1;
  const isLastAdmin = (user: Member) =>
    isLastOwner(user) || (isAdministering(user) && user.state === 'active' && activeAdminCount <= 1);
  const lastLabel = (user: Member) =>
    isLastOwner(user) ? 'Cannot modify the last owner' : 'Cannot modify the last admin';

  const filtered = useMemo(() => {
    let result = users;
    if (search.trim()) {
      const q = search.toLowerCase();
      result = result.filter((u) => u.name.toLowerCase().includes(q) || u.email.toLowerCase().includes(q));
    }
    if (roleFilter !== 'all') {
      result = result.filter((u) => u.role === roleFilter);
    }
    result = result.filter((u) => matchesStatus(u, statusFilter));
    return result;
  }, [users, search, roleFilter, statusFilter]);

  const hasFilters = !!search || roleFilter !== 'all' || statusFilter !== 'current';

  const handleRoleChange = (userId: number, role: string) => {
    router.patch(`${basePath}/${userId}`, { user: { role } }, { preserveScroll: true });
  };

  const handlePromoteViewer = (userId: number, name: string) => {
    modals.openConfirmModal({
      title: 'Make employee',
      children: (
        <Text size="sm">
          <b>{name}</b> will get member access to this company. They must finish onboarding and connect at least one CLI
          before they can run agents.
        </Text>
      ),
      labels: { confirm: 'Make Employee', cancel: 'Cancel' },
      onConfirm: () => handleRoleChange(userId, 'employee'),
    });
  };

  const handleMakeOwner = (userId: number, name: string) => {
    modals.openConfirmModal({
      title: 'Make owner',
      children: (
        <Text size="sm">
          <b>{name}</b> will manage this workspace&apos;s billing, its workers and how people sign in, and can make or
          remove other owners.
        </Text>
      ),
      labels: { confirm: 'Make Owner', cancel: 'Cancel' },
      onConfirm: () => handleRoleChange(userId, 'owner'),
    });
  };

  const handleStateEvent = (userId: number, event: string) => {
    router.patch(`${basePath}/${userId}`, { user: { stateEvent: event } }, { preserveScroll: true });
  };

  const handleResend = (userId: number) => {
    router.post(`${basePath}/${userId}/resend`, {}, { preserveScroll: true });
  };

  const handleDelete = (userId: number, name: string) => {
    const owner = users.find((u) => u.id === userId);
    if (owner && projectHandover?.projects.some((p) => p.ownerId === userId)) {
      setHandoverFor(owner);
      return;
    }
    modals.openConfirmModal({
      title: 'Remove member',
      children: (
        <Text size="sm">
          Remove <b>{name}</b> from this company? They lose access to every project in it. This action cannot be undone.
        </Text>
      ),
      labels: { confirm: 'Remove', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => router.delete(`${basePath}/${userId}`, { preserveScroll: true }),
    });
  };

  return (
    <Box>
      <PageHeader
        title={title}
        subtitle={subtitle}
        actions={
          canManageMembers ? (
            <Button leftSection={<IconPlus size={16} />} onClick={() => setInviteOpen(true)}>
              Invite Member
            </Button>
          ) : undefined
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
        <Select
          aria-label="Filter by role"
          data={ROLE_FILTER_OPTIONS}
          value={roleFilter}
          onChange={(value) => setRoleFilter(value ?? 'all')}
          allowDeselect={false}
          w={140}
        />
        <Select
          aria-label="Filter by status"
          data={STATUS_FILTER_OPTIONS}
          value={statusFilter}
          onChange={(value) => setStatusFilter(value ?? 'current')}
          allowDeselect={false}
          w={170}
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
            title={hasFilters ? 'No members match your filters' : 'No members yet'}
          />
        </Box>
      ) : (
        <ResourceTableShell minWidth={900}>
          <Table highlightOnHover>
            <Table.Thead style={{ backgroundColor: 'var(--app-bg-deep)' }}>
              <Table.Tr>
                <ResourceTh>User</ResourceTh>
                <ResourceTh>Role</ResourceTh>
                <ResourceTh>Status</ResourceTh>
                <ResourceTh>Projects &amp; teams</ResourceTh>
                <ResourceTh>Invited</ResourceTh>
                {canManageMembers && (
                  <ResourceTh align="right" w={60}>
                    Actions
                  </ResourceTh>
                )}
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {filtered.map((user) => {
                const isSelf = currentUser != null && user.id === currentUser.id;
                const hasRoleItem = showRoleActions && (user.role !== 'viewer' || user.state === 'active');
                const hasStateItem = user.state === 'active' || user.state === 'suspended';
                return (
                  <Table.Tr
                    key={user.id}
                    style={{
                      height: 60,
                      opacity: user.state === 'suspended' ? 0.52 : undefined,
                    }}
                  >
                    <Table.Td>
                      <Group gap="sm" wrap="nowrap">
                        <Avatar
                          size={32}
                          radius="xl"
                          styles={{
                            root: isSelf
                              ? {
                                  background: 'var(--app-action-selected)',
                                  border: '1px solid var(--app-primary)',
                                  color: 'var(--app-primary)',
                                }
                              : {
                                  background: 'var(--app-bg-elevated)',
                                  border: '1px solid var(--app-border-default)',
                                  color: 'var(--app-text-secondary)',
                                },
                          }}
                        >
                          {getInitials(user.name)}
                        </Avatar>
                        <Box style={{ minWidth: 0 }}>
                          <Group gap={7} wrap="nowrap">
                            {/* The name is the way into the org-visible member
                                profile (/user/:id) — every member can open it,
                                so it is not gated on the admin-only actions
                                column next to it. */}
                            <Text
                              component={Link}
                              href={userPath(user.id)}
                              fw={500}
                              size="sm"
                              c="var(--app-text-primary)"
                              td="none"
                              style={{ textDecoration: 'none' }}
                            >
                              {user.name}
                            </Text>
                            {isSelf && (
                              <Badge
                                size="xs"
                                variant="default"
                                miw="max-content"
                                styles={{
                                  root: {
                                    color: 'var(--app-primary)',
                                    background: 'var(--app-action-selected)',
                                    borderColor: 'var(--app-primary)',
                                  },
                                }}
                              >
                                You
                              </Badge>
                            )}
                            {isAgencyRow(user) && <PartnerBadge agencyName={user.agencyName} />}
                          </Group>
                          <Text size="xs" c="dimmed">
                            {user.email}
                          </Text>
                        </Box>
                      </Group>
                    </Table.Td>
                    <Table.Td>
                      <RoleTag role={user.role} />
                    </Table.Td>
                    <Table.Td>
                      <MemberStatusBadge member={user} />
                    </Table.Td>
                    <Table.Td>
                      <MemberProjectsCell member={user} projects={memberProjects[user.id] ?? []} />
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm" c="var(--app-text-primary)">
                        {formatDateMedium(user.invitedAt ?? user.createdAt)}
                      </Text>
                      <Text size="xs" c="dimmed">
                        {isAgencyRow(user)
                          ? `Added by ${user.agencyName ?? 'the partner'}`
                          : user.invitedBy
                            ? `by ${user.invitedBy.name}`
                            : 'Self-registered'}
                      </Text>
                    </Table.Td>
                    {/* The row menu holds only membership-mutating items, so without the
                        permission there is nothing left for it to offer — the column goes with it. */}
                    {canManageMembers && (
                      <Table.Td>
                        {isSelf || isAgencyRow(user) || (user.role === 'owner' && !isOwner) ? null : (
                          <Group gap={4} justify="flex-end" wrap="nowrap">
                            {user.state === 'invited' && (
                              <Button
                                variant="subtle"
                                size="compact-xs"
                                leftSection={<IconMailForward size={14} />}
                                aria-label={`Resend invitation to ${user.name}`}
                                onClick={() => handleResend(user.id)}
                              >
                                Resend
                              </Button>
                            )}
                            <Menu position="bottom-end" withArrow>
                              <Menu.Target>
                                <ActionIcon variant="subtle" size="sm" aria-label={`Actions for ${user.name}`}>
                                  <IconDotsVertical size={16} />
                                </ActionIcon>
                              </Menu.Target>
                              <Menu.Dropdown>
                                {showRoleActions && user.role === 'employee' && (
                                  <Menu.Item
                                    leftSection={<IconUserCheck size={14} />}
                                    onClick={() => handleRoleChange(user.id, 'admin')}
                                  >
                                    Make Admin
                                  </Menu.Item>
                                )}
                                {showRoleActions && user.role === 'viewer' && user.state === 'active' && (
                                  <Menu.Item
                                    leftSection={<IconUserCheck size={14} />}
                                    onClick={() => handlePromoteViewer(user.id, user.name)}
                                  >
                                    Make Employee
                                  </Menu.Item>
                                )}
                                {showRoleActions && isOwner && (user.role === 'admin' || user.role === 'employee') && (
                                  <Menu.Item
                                    leftSection={<IconCrown size={14} />}
                                    onClick={() => handleMakeOwner(user.id, user.name)}
                                  >
                                    Make Owner
                                  </Menu.Item>
                                )}
                                {showRoleActions && user.role === 'owner' && (
                                  <Tooltip label={lastLabel(user)} disabled={!isLastOwner(user)}>
                                    <Menu.Item
                                      leftSection={<IconUserOff size={14} />}
                                      disabled={isLastOwner(user)}
                                      onClick={() => handleRoleChange(user.id, 'admin')}
                                    >
                                      Make Admin
                                    </Menu.Item>
                                  </Tooltip>
                                )}
                                {showRoleActions && user.role === 'admin' && (
                                  <Tooltip label="Cannot modify the last admin" disabled={!isLastAdmin(user)}>
                                    <Menu.Item
                                      leftSection={<IconUserOff size={14} />}
                                      disabled={isLastAdmin(user)}
                                      onClick={() => handleRoleChange(user.id, 'employee')}
                                    >
                                      Make Employee
                                    </Menu.Item>
                                  </Tooltip>
                                )}
                                {hasRoleItem && hasStateItem && <Menu.Divider />}
                                {user.state === 'active' && (
                                  <Tooltip label={lastLabel(user)} disabled={!isLastAdmin(user)}>
                                    <Menu.Item
                                      disabled={isLastAdmin(user)}
                                      onClick={() => handleStateEvent(user.id, 'suspend')}
                                    >
                                      Suspend
                                    </Menu.Item>
                                  </Tooltip>
                                )}
                                {user.state === 'suspended' && (
                                  <Menu.Item onClick={() => handleStateEvent(user.id, 'activate')}>Activate</Menu.Item>
                                )}
                                {(hasRoleItem || hasStateItem) && <Menu.Divider />}
                                <Tooltip label={lastLabel(user)} disabled={!isLastAdmin(user)}>
                                  <Menu.Item
                                    color="red"
                                    leftSection={<IconTrash size={14} />}
                                    disabled={isLastAdmin(user)}
                                    onClick={() => handleDelete(user.id, user.name)}
                                  >
                                    Remove
                                  </Menu.Item>
                                </Tooltip>
                              </Menu.Dropdown>
                            </Menu>
                          </Group>
                        )}
                      </Table.Td>
                    )}
                  </Table.Tr>
                );
              })}
            </Table.Tbody>
          </Table>
        </ResourceTableShell>
      )}

      {handoverFor && projectHandover && (
        <ProjectHandoverModal
          title="Remove member"
          intro={
            <Text size="sm">
              Remove <b>{handoverFor.name || handoverFor.email}</b> from this company? They lose access to every project
              in it. This action cannot be undone.
            </Text>
          }
          confirmLabel="Transfer and remove"
          subject="They"
          leavingUserId={handoverFor.id}
          handover={projectHandover}
          submitting={removing}
          onClose={() => setHandoverFor(null)}
          onConfirm={(handover) => {
            setRemoving(true);
            router.delete(`${basePath}/${handoverFor.id}`, {
              data: { handover },
              preserveScroll: true,
              onSuccess: () => setHandoverFor(null),
              onFinish: () => setRemoving(false),
            });
          }}
        />
      )}

      {canManageMembers && (
        <InviteMemberDrawer
          opened={inviteOpen}
          onClose={() => setInviteOpen(false)}
          basePath={basePath}
          projects={inviteProjects}
          canInviteOwners={isOwner}
        />
      )}
    </Box>
  );
};
