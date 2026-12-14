import { router } from '@inertiajs/react';
import { ActionIcon, Avatar, Box, Button, Group, Text, Tooltip, UnstyledButton } from '@mantine/core';
import { IconArrowRight, IconClock, IconLock, IconSettings, IconStar, IconStarFilled } from '@tabler/icons-react';

import type { Project } from '@/types/generated';

import { companyProjectSettingsPath } from 'shared/routes';
import { Identicon, StatusBadge } from 'shared/ui';

import classes from './ProjectCard.module.css';

interface ProjectCardProps {
  project: Project;
  /** Sessions of this project waiting for a worker; absent while none waits. */
  waiting?: number;
  onClick?: () => void;
  onToggleFavorite?: () => void;
}

const formatRelativeTime = (dateString?: string | null): string => {
  if (!dateString) return 'Not yet active';

  const date = new Date(dateString);
  const now = new Date();
  const diffMs = now.getTime() - date.getTime();
  const diffMins = Math.floor(diffMs / 60000);
  const diffHours = Math.floor(diffMins / 60);
  const diffDays = Math.floor(diffHours / 24);

  if (diffDays >= 7) return `Updated ${date.toLocaleDateString()}`;
  if (diffDays >= 1) return `Updated ${diffDays}d ago`;
  if (diffHours >= 1) return `Updated ${diffHours}h ago`;
  if (diffMins >= 1) return `Updated ${diffMins}m ago`;
  return 'Updated just now';
};

const pluralize = (count: number, singular: string) => (count === 1 ? singular : `${singular}s`);

const StatItem = ({ value, label }: { value: number; label: string }) => (
  <Box className={classes.stat}>
    <Group gap={5} align="baseline">
      <Text className={classes.statNum}>{value}</Text>
      <Text className={classes.statLabel}> {pluralize(value, label)}</Text>
    </Group>
  </Box>
);

const MemberAvatars = ({ members, total }: { members: { id: number; initials: string }[]; total: number }) => {
  const overflow = total - members.length;
  return (
    <Group gap={0} aria-label={`${total} ${pluralize(total, 'member')}`}>
      {members.map((member) => (
        <Avatar key={member.id} size={24} radius="xl" className={classes.memberAvatar}>
          {member.initials}
        </Avatar>
      ))}
      {overflow > 0 && (
        <Avatar size={24} radius="xl" className={classes.memberAvatar}>
          +{overflow}
        </Avatar>
      )}
    </Group>
  );
};

// The star sits OUTSIDE the card's click area: a button inside a button is
// invalid HTML, and the whole tile body opens the project. Absolutely
// positioned in the corner so the header row keeps its own layout — the row
// reserves the space via `.headerRow`'s padding.
const FavoriteButton = ({ project, onToggle }: { project: Project; onToggle: () => void }) => {
  const label = project.favorite ? `Remove ${project.name} from favorites` : `Add ${project.name} to favorites`;

  return (
    <Tooltip label={label} openDelay={300}>
      <ActionIcon
        variant="subtle"
        color={project.favorite ? 'yellow' : 'gray'}
        size="sm"
        className={classes.favoriteButton}
        aria-label={label}
        aria-pressed={project.favorite}
        onClick={(e) => {
          e.stopPropagation();
          onToggle();
        }}
      >
        {project.favorite ? <IconStarFilled size={15} /> : <IconStar size={15} />}
      </ActionIcon>
    </Tooltip>
  );
};

export const ProjectCard = ({ project, waiting, onClick, onToggleFavorite }: ProjectCardProps) => {
  const isArchived = project.state === 'archived';

  return (
    <Box className={`${classes.card} ${isArchived ? classes.archived : ''}`}>
      {onToggleFavorite && <FavoriteButton project={project} onToggle={onToggleFavorite} />}
      <UnstyledButton onClick={onClick} className={classes.clickArea}>
        <Group gap={12} align="center" wrap="nowrap" className={classes.headerRow}>
          <Box className={classes.avatar}>
            <Identicon seed={project.name} size={24} />
          </Box>
          <Tooltip label={project.description} disabled={!project.description} openDelay={300}>
            <Text className={classes.name} title={project.name}>
              {project.name}
            </Text>
          </Tooltip>
          {waiting ? (
            <StatusBadge
              tone="warning"
              className={classes.statusBadge}
              leftSection={<IconClock size={12} stroke={2.2} aria-hidden />}
            >
              {waiting} waiting
            </StatusBadge>
          ) : null}
          {project.visibility === 'company_admins' ? null : (
            <StatusBadge
              tone="neutral"
              className={classes.statusBadge}
              leftSection={<IconLock size={12} stroke={2.2} aria-hidden />}
            >
              {project.visibility === 'private' ? 'Only me' : 'Owners only'}
            </StatusBadge>
          )}
          <StatusBadge state={project.state} className={classes.statusBadge} />
        </Group>

        <Box className={classes.statsGrid}>
          <StatItem value={project.sessionsCount} label="session" />
          <StatItem value={project.workflowsCount} label="workflow" />
          <StatItem value={project.boardTasksCount} label="task" />
        </Box>

        <Group justify="space-between" align="center" wrap="nowrap" gap={12}>
          <Group gap={6} wrap="nowrap" className={classes.activity}>
            <IconClock size={13} style={{ flexShrink: 0 }} />
            <Text className={classes.activityText}>{formatRelativeTime(project.lastActivityAt)}</Text>
          </Group>
          <MemberAvatars members={project.members} total={project.membersCount} />
        </Group>
      </UnstyledButton>

      <Group gap={8} className={classes.actions}>
        <Button
          variant="light"
          color="brand"
          leftSection={<IconArrowRight size={14} />}
          size="sm"
          className={classes.openButton}
          onClick={(e) => {
            e.stopPropagation();
            onClick?.();
          }}
        >
          Open
        </Button>
        <Button
          variant="default"
          leftSection={<IconSettings size={14} />}
          size="sm"
          onClick={(e) => {
            e.stopPropagation();
            router.visit(companyProjectSettingsPath(project.id));
          }}
        >
          Settings
        </Button>
      </Group>
    </Box>
  );
};
