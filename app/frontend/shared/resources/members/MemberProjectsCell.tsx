import { Link } from '@inertiajs/react';
import { Anchor, Button, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import type { Member } from '@/types/generated';

import { companyProjectPath } from 'shared/routes';

export interface MemberProject {
  id: number;
  name: string;
  owner: boolean;
  teams: { name: string; paused: boolean }[];
}

const COLLAPSED_COUNT = 3;

// What a company role opens without being on a project (Project#opened_by_role?).
const ROLE_ACCESS: Partial<Record<Member['role'], string>> = {
  owner: 'All projects except private ones',
  admin: 'All projects open to company admins',
};

interface MemberProjectsCellProps {
  member: Pick<Member, 'name' | 'role' | 'state'>;
  projects: MemberProject[];
}

export function MemberProjectsCell({ member, projects }: MemberProjectsCellProps) {
  const [expanded, setExpanded] = useState(false);
  const roleAccess = member.state === 'active' ? ROLE_ACCESS[member.role] : undefined;
  const shown = expanded ? projects : projects.slice(0, COLLAPSED_COUNT);
  const hiddenCount = projects.length - COLLAPSED_COUNT;

  if (!roleAccess && projects.length === 0) {
    return (
      <Text size="sm" c="dimmed">
        —
      </Text>
    );
  }

  return (
    <Stack gap={2} align="flex-start" py={4}>
      {roleAccess && (
        <Text size="xs" c="dimmed">
          {roleAccess}
        </Text>
      )}
      {shown.map((project) => {
        const teams = project.teams.map((team) => (team.paused ? `${team.name} (paused)` : team.name));
        const details = [project.owner && 'Owner', ...teams].filter(Boolean).join(', ');
        return (
          <Text key={project.id} size="sm">
            <Anchor component={Link} href={companyProjectPath(project.id)} size="sm">
              {project.name}
            </Anchor>
            {details && (
              <Text span size="xs" c="dimmed">
                {` · ${details}`}
              </Text>
            )}
          </Text>
        );
      })}
      {hiddenCount > 0 && (
        <Button
          variant="subtle"
          size="compact-xs"
          aria-expanded={expanded}
          aria-label={expanded ? `Show fewer projects of ${member.name}` : `Show all projects of ${member.name}`}
          onClick={() => setExpanded(!expanded)}
        >
          {expanded ? 'Show less' : `+${hiddenCount} more`}
        </Button>
      )}
    </Stack>
  );
}
