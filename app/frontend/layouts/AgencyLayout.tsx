import { Link, usePage } from '@inertiajs/react';
import { Anchor, Badge, Box, Container, Group, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import type { ReactNode } from 'react';
import { useEffect, useRef } from 'react';

import {
  agencyAgentsPath,
  agencyClientsPath,
  agencyDashboardPath,
  agencyStaffIndexPath,
  agencyTemplatesPath,
  attentionPath,
} from 'shared/routes';
import { BrandLockup, type SharedProps } from 'shared/ui';

/** Shared by every page of the agency console (Web::Agency::ApplicationController). */
export interface AgencyShared {
  id: number;
  slug: string;
  name: string;
  state: 'active' | 'suspended' | 'terminated';
  role: 'admin' | 'member';
  canManage: boolean;
}

export type AgencyPageProps = SharedProps & { agency: AgencyShared };

export type AgencySection = 'dashboard' | 'clients' | 'staff' | 'agents' | 'templates';

interface AgencyLayoutProps {
  children: ReactNode;
  section: AgencySection;
}

const SECTIONS: { key: AgencySection; label: string; path: (slug: string) => string }[] = [
  { key: 'dashboard', label: 'Dashboard', path: (slug) => agencyDashboardPath(slug) },
  { key: 'clients', label: 'Clients', path: (slug) => agencyClientsPath(slug) },
  { key: 'staff', label: 'Staff', path: (slug) => agencyStaffIndexPath(slug) },
  { key: 'agents', label: 'Agents', path: (slug) => agencyAgentsPath(slug) },
  { key: 'templates', label: 'Templates', path: (slug) => agencyTemplatesPath(slug) },
];

/**
 * The agency console (docs/design/agency-partners.md §8.1). It belongs to no
 * workspace, so it has no company rail: the agency's sections across the top and
 * a way back into the workspaces.
 */
export function AgencyLayout({ children, section }: AgencyLayoutProps) {
  const { agency, flash, currentUser } = usePage<AgencyPageProps>().props;

  const prevFlashRef = useRef<typeof flash | undefined>(undefined);
  useEffect(() => {
    if (!flash || flash === prevFlashRef.current) return;
    prevFlashRef.current = flash;
    if (typeof flash.alert === 'string') notifications.show({ message: flash.alert, color: 'red' });
    if (typeof flash.notice === 'string') notifications.show({ message: flash.notice, color: 'green' });
  }, [flash]);

  return (
    <Box mih="100dvh" bg="var(--app-bg-default)">
      <Box component="header" style={{ borderBottom: '1px solid var(--app-border-default)' }}>
        <Container size="xl" py="sm">
          <Group justify="space-between" wrap="wrap" gap="sm">
            <Group gap="lg" wrap="wrap">
              <Anchor component={Link} href={agencyDashboardPath(agency.slug)} aria-label={`${agency.name} console`}>
                <Group gap="xs" wrap="nowrap">
                  <BrandLockup size="xs" />
                  <Text fw={600} c="var(--app-text-primary)">
                    {agency.name}
                  </Text>
                </Group>
              </Anchor>
              {agency.state === 'suspended' && (
                <Badge color="yellow" variant="light">
                  Suspended
                </Badge>
              )}
              <Group component="nav" aria-label="Agency" gap="md">
                {SECTIONS.map((item) => (
                  <Anchor
                    key={item.key}
                    component={Link}
                    href={item.path(agency.slug)}
                    size="sm"
                    fw={item.key === section ? 600 : 400}
                    c={item.key === section ? 'var(--app-text-primary)' : 'var(--app-text-secondary)'}
                    aria-current={item.key === section ? 'page' : undefined}
                  >
                    {item.label}
                  </Anchor>
                ))}
              </Group>
            </Group>
            <Group gap="md">
              <Anchor component={Link} href={attentionPath()} size="sm" c="var(--app-text-secondary)">
                Needs attention
              </Anchor>
              <Anchor href="/" size="sm" c="var(--app-text-secondary)">
                Workspaces
              </Anchor>
              {currentUser && (
                <Text size="sm" c="var(--app-text-tertiary)">
                  {currentUser.name}
                </Text>
              )}
            </Group>
          </Group>
        </Container>
      </Box>
      <Container size="xl" py={28} component="main" id="app-main">
        {children}
      </Container>
    </Box>
  );
}
