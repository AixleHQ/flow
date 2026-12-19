import { usePage } from '@inertiajs/react';
import { Anchor, Box, Group, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import type { ReactNode } from 'react';
import { useEffect, useRef } from 'react';

import { useInboxCount, useInboxStream, useInboxTitle } from 'shared/lib/hooks/useInbox';
import { docsPath } from 'shared/routes';
import {
  AppSidebar,
  BrandLockup,
  FullPageLoader,
  LegalLinks,
  MarketplaceBanner,
  type SharedProps,
  type SidebarAgency,
  TrialBanner,
} from 'shared/ui';

import classes from './AuthLayout.module.css';

interface AuthLayoutProps {
  children: ReactNode;
  projectId?: string;
  currentTab?: string;
  noPadding?: boolean;
  /** The agency console: the same shell, with the agency's sections in the sidebar. */
  agency?: SidebarAgency;
}

export function AuthLayout({ children, projectId: propProjectId, noPadding, agency }: AuthLayoutProps) {
  const pageProps = usePage<SharedProps & { project?: { id: number; name: string } }>().props;
  const { currentUser, flash, projects = [], permissions } = pageProps;
  const unreadCount = useInboxCount();
  useInboxStream();
  useInboxTitle(currentUser ? unreadCount : 0);

  const projectId = propProjectId ?? (pageProps.project ? String(pageProps.project.id) : undefined);
  const context = projectId ? 'project' : 'company';

  // Start undefined (not the current flash) so a flash that is already present
  // on the first mount is shown, not suppressed. This layout is mounted fresh
  // after a redirect (e.g. catalog "Duplicate to project" lands on the builder,
  // which uses this layout as a persistent project layout), and the flash —
  // including the "needs setup" summary — arrives with that first render.
  const prevFlashRef = useRef<typeof flash | undefined>(undefined);
  useEffect(() => {
    if (flash === prevFlashRef.current) return;
    prevFlashRef.current = flash;
    if (typeof flash.notice === 'string') {
      notifications.show({ message: flash.notice, color: 'green' });
    }
    if (typeof flash.alert === 'string') {
      notifications.show({ message: flash.alert, color: 'red' });
    }
    if (typeof flash.info === 'string') {
      notifications.show({ message: flash.info });
    }
    // "Needs setup" summary after copying a workflow from the catalog: a list of
    // resources that were not copied / need manual setup (secrets, assets, etc).
    // NOTE: Inertia camelizes prop keys, so the Rails `needs_setup` flash key
    // arrives here as `needsSetup` — reading `needs_setup` silently misses it.
    const needsSetup = flash.needsSetup;
    if (Array.isArray(needsSetup) && needsSetup.length > 0) {
      notifications.show({
        title: 'Some resources need setup',
        message: needsSetup.join(' '),
        color: 'yellow',
        autoClose: false,
      });
    }
  }, [flash]);

  if (!currentUser) {
    return <FullPageLoader />;
  }

  const isOnboardingCompleted = currentUser.onboardingState === 'completed';
  // Onboarding is a workspace's; a person on an agency's staff may belong to none.
  const showChrome = isOnboardingCompleted || agency != null;

  return (
    <Box className={classes.root}>
      {/* Above the sidebar as well as the content: a workspace that has spent
          its free capacity looks, from every other screen, like sessions that
          silently never start. */}
      {!agency && <TrialBanner />}
      {!agency && <MarketplaceBanner />}
      <Box className={classes.shell}>
        {showChrome && (
          <AppSidebar
            projectId={projectId}
            context={context}
            agency={agency}
            projects={projects}
            currentProjectId={projectId ?? null}
            permissions={permissions}
          />
        )}
        <Box className={classes.contentColumn}>
          {/* First tab stop: without it, reaching page content costs ~21 Tab
              presses past the sidebar's nav links, switcher and user menu. */}
          <a href="#app-main" className="app-skip-link">
            Skip to content
          </a>
          <Box
            component="main"
            id="app-main"
            tabIndex={-1}
            className={noPadding ? classes.mainNoPadding : classes.main}
          >
            {children}
          </Box>
          {showChrome && (
            <Box component="footer" className={classes.footer}>
              <span className={classes.poweredBy}>
                <Text component="span" size="xs" lh={1}>
                  Powered by
                </Text>
                <BrandLockup size="xs" />
              </span>
              <Group gap="md" justify="center">
                <Anchor
                  href={docsPath()}
                  target="_blank"
                  rel="noopener noreferrer"
                  size="xs"
                  c="var(--app-text-tertiary)"
                >
                  Docs
                </Anchor>
                <LegalLinks />
              </Group>
            </Box>
          )}
        </Box>
      </Box>
    </Box>
  );
}
