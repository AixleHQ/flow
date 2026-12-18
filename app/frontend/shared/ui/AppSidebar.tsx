import { Link, router, usePage } from '@inertiajs/react';
import { Drawer, Menu, Popover, ScrollArea, Tooltip, UnstyledButton } from '@mantine/core';
import { useDisclosure, useMediaQuery } from '@mantine/hooks';
import {
  IconAlertCircle,
  IconAlertTriangle,
  IconBolt,
  IconBook,
  IconBrowser,
  IconBuildingCommunity,
  IconBuildingStore,
  IconChartBar,
  IconCheck,
  IconClipboardCheck,
  IconChevronDown,
  IconCpu,
  IconFiles,
  IconGitBranch,
  IconGitMerge,
  IconInbox,
  IconKey,
  IconLayoutDashboard,
  IconLayoutGrid,
  IconLayoutKanban,
  IconLayoutSidebar,
  IconListCheck,
  IconLogout,
  IconMenu2,
  IconMessage,
  IconPin,
  IconPinFilled,
  IconPlug,
  IconPlugConnected,
  IconRobot,
  IconRoute,
  IconSearch,
  IconServer,
  IconSettings,
  IconTemplate,
  IconSparkles,
  IconStar,
  IconStarFilled,
  IconTerminal2,
  IconTicket,
  IconTool,
  IconUser,
  IconUsers,
  IconUsersGroup,
  IconWand,
} from '@tabler/icons-react';
import { Fragment, useCallback, useEffect, useMemo, useState } from 'react';

import type { CurrentUser, Membership } from '@/types/generated';

import { CreateProjectModal } from 'shared/components/CreateProjectModal';
import { FeedbackModal } from 'shared/components/FeedbackModal';
import { phName, phSlug } from 'shared/lib/analytics';
import { getInitials } from 'shared/lib/getInitials';
import { useCompanySlug } from 'shared/lib/hooks/useCompanySlug';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { inboxCountLabel, useInboxCount } from 'shared/lib/hooks/useInbox';
import { EXPAND_SIDEBAR_EVENT, TOUR_EVENTS, useProductTour } from 'shared/lib/productTour';
import { confirmLeave } from 'shared/lib/unsaved-changes/guards';
import {
  agencyAttentionPath,
  agencyClientsPath,
  agencyConsolePath,
  agencyDashboardPath,
  agencyStaffIndexPath,
  agencyTemplatesPath,
  attentionPath,
  companyAnalyticsPath,
  companyAssetsPath,
  companyMembersPath,
  companyPagesPath,
  companySettingsPath,
  companyProjectAgentsPath,
  companyProjectAixleBuilderPath,
  companyProjectAnalyticsPath,
  companyProjectAssetsPath,
  companyProjectBoardPath,
  companyProjectConfigItemsPath,
  companyProjectFavoritePath,
  companyProjectIntegrationsPath,
  companyProjectMCPServersPath,
  companyProjectMembersPath,
  companyProjectOverviewIndexPath,
  companyProjectPagesPath,
  companyProjectPath,
  companyProjectRepositoriesPath,
  companyProjectReviewsPath,
  companyProjectRunnersPath,
  companyProjectTrackersPath,
  companyProjectTriggersPath,
  companyProjectSessionsPath,
  companyProjectSettingsPath,
  companyProjectSkillsPath,
  companyProjectTasksPath,
  companyProjectTeamsPath,
  companyProjectToolsPath,
  companyProjectWorkflowsPath,
  companyProjectsPath,
  companySessionsPath,
  companyTemplatesPath,
  companyWorkersPath,
  dashboardPath,
  docsPath,
  notificationsPath,
  pinCompanyMembershipPath,
  profilePath,
  templatesPath,
} from 'shared/routes';

import classes from './AppSidebar.module.css';
import { ColorSchemeToggle } from './ColorSchemeToggle';
import type { SharedPermissions, SharedProject, SharedProps, SidebarAgency } from './types';

const SIDEBAR_WIDTH = 220;
const SIDEBAR_COLLAPSED_WIDTH = 60;
const STORAGE_KEY = 'sidebar-collapsed';
const GROUPS_STORAGE_KEY = 'sidebar-collapsed-groups';

const readCollapsedGroups = (): Set<string> => {
  try {
    const raw = localStorage.getItem(GROUPS_STORAGE_KEY);
    return raw ? new Set(JSON.parse(raw) as string[]) : new Set();
  } catch {
    return new Set();
  }
};

const writeCollapsedGroups = (groups: Set<string>) => {
  try {
    localStorage.setItem(GROUPS_STORAGE_KEY, JSON.stringify([...groups]));
  } catch {
    // localStorage unavailable (private browsing, quota exceeded)
  }
};

// True for the clicks the browser handles itself on a link — Cmd/Ctrl+click (new tab),
// Shift+click (new window), Alt+click (download) and anything but the primary button.
const isModifiedClick = (event: React.MouseEvent): boolean =>
  event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0;

const handleLogout = () => confirmLeave(() => router.delete('/logout'));

// ─── Nav item definition ──────────────────────────────────────────────────────

// The resources a member brings for their own processes, which the product tour points at as one block.
const OWN_TOOLS = 'nav-own-tools';

interface NavItem {
  label: string;
  icon: React.ReactNode;
  path: string;
  adminOnly?: boolean;
  /** The product tour's anchor (`data-tour`). */
  tourId?: string;
  /** Consecutive items with the same value are wrapped in one element with it as its `data-tour`. */
  tourGroup?: string;
  // Opens in a new tab as a plain anchor: an Inertia <Link> intercepts the click and visits in place.
  external?: boolean;
  /** A count shown after the label, when above zero. */
  count?: number;
  /** Other paths that open this same page. */
  alsoActiveOn?: string[];
  /** Path prefixes of pages that belong to this item though they live under another item's path. */
  ownsPrefixes?: string[];
}

const COMPANY_TEMPLATE_PREFIX = '/templates/company--';

function isNavItemActive(item: NavItem, currentPath: string, items: NavItem[]): boolean {
  if (item.external) return false;
  if (item.ownsPrefixes?.some((prefix) => currentPath.startsWith(prefix))) return true;
  if (items.some((other) => other !== item && other.ownsPrefixes?.some((prefix) => currentPath.startsWith(prefix))))
    return false;
  return (
    currentPath === item.path ||
    currentPath.startsWith(item.path + '/') ||
    (item.alsoActiveOn?.includes(currentPath) ?? false)
  );
}

interface NavGroup {
  label?: string;
  items: NavItem[];
}

// ─── Agency console nav (docs/design/agency-partners.md §8.1) ────────────────

const buildAgencyNavGroups = (slug: string): NavGroup[] => [
  {
    label: 'Agency',
    items: [
      {
        label: 'Dashboard',
        icon: <IconChartBar size={18} />,
        path: agencyDashboardPath(slug),
        alsoActiveOn: [agencyConsolePath(slug)],
      },
      { label: 'Clients', icon: <IconBuildingStore size={18} />, path: agencyClientsPath(slug) },
      { label: 'Staff', icon: <IconUsers size={18} />, path: agencyStaffIndexPath(slug) },
      { label: 'Templates', icon: <IconTemplate size={18} />, path: agencyTemplatesPath(slug) },
    ],
  },
  {
    label: 'Across clients',
    items: [{ label: 'Needs attention', icon: <IconAlertCircle size={18} />, path: agencyAttentionPath(slug) }],
  },
];

// ─── Project-level nav ────────────────────────────────────────────────────────

const buildProjectNavGroups = (
  projectId: string,
  { externalRunners, pages }: { externalRunners: boolean; pages: { available: boolean; openReviews: number } },
): NavGroup[] => [
  {
    items: [
      { label: 'Overview', icon: <IconLayoutDashboard size={18} />, path: companyProjectOverviewIndexPath(projectId) },
    ],
  },
  {
    label: 'Work',
    items: [
      {
        label: 'Boards',
        icon: <IconLayoutKanban size={18} />,
        path: companyProjectBoardPath(projectId),
        tourId: 'nav-tasks',
      },
      { label: 'Tasks', icon: <IconListCheck size={18} />, path: companyProjectTasksPath(projectId) },
      {
        label: 'Workflows',
        icon: <IconGitMerge size={18} />,
        path: companyProjectWorkflowsPath(projectId),
        tourId: 'nav-workflows',
      },
      {
        label: 'Triggers',
        icon: <IconBolt size={18} />,
        path: companyProjectTriggersPath(projectId),
        tourId: 'nav-triggers',
      },
      // One entry: agent sessions and workflow runs share a single list.
      {
        label: 'Sessions & Runs',
        icon: <IconTerminal2 size={18} />,
        path: companyProjectSessionsPath(projectId),
        tourId: 'nav-sessions',
      },
      {
        label: 'Assets',
        icon: <IconFiles size={18} />,
        path: companyProjectAssetsPath(projectId),
        tourId: 'nav-assets',
      },
      ...(pages.available
        ? [
            { label: 'Pages', icon: <IconBrowser size={18} />, path: companyProjectPagesPath(projectId) },
            {
              label: 'Reviews',
              icon: <IconClipboardCheck size={18} />,
              path: companyProjectReviewsPath(projectId),
              count: pages.openReviews,
            },
          ]
        : []),
    ],
  },
  {
    label: 'Resources',
    items: [
      {
        label: 'Agents',
        icon: <IconRobot size={18} />,
        path: companyProjectAgentsPath(projectId),
        tourId: 'nav-agents',
      },
      {
        label: 'Wrappers',
        icon: <IconTool size={18} />,
        path: companyProjectToolsPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      {
        label: 'Skills',
        icon: <IconSparkles size={18} />,
        path: companyProjectSkillsPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      {
        label: 'Connectors',
        icon: <IconPlugConnected size={18} />,
        path: companyProjectMCPServersPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      {
        label: 'Repositories',
        icon: <IconGitBranch size={18} />,
        path: companyProjectRepositoriesPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      {
        label: 'Trackers',
        icon: <IconTicket size={18} />,
        path: companyProjectTrackersPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      {
        label: 'Integrations',
        icon: <IconPlug size={18} />,
        path: companyProjectIntegrationsPath(projectId),
        tourGroup: OWN_TOOLS,
      },
      ...(externalRunners
        ? [{ label: 'Runners', icon: <IconServer size={18} />, path: companyProjectRunnersPath(projectId) }]
        : []),
    ],
  },
  {
    label: 'Admin',
    items: [
      {
        label: 'Secrets & Variables',
        icon: <IconKey size={18} />,
        path: companyProjectConfigItemsPath(projectId),
      },
      { label: 'Members', icon: <IconUsers size={18} />, path: companyProjectMembersPath(projectId) },
      { label: 'Teams', icon: <IconUsersGroup size={18} />, path: companyProjectTeamsPath(projectId) },
      { label: 'Analytics', icon: <IconChartBar size={18} />, path: companyProjectAnalyticsPath(projectId) },
      {
        label: 'Settings',
        icon: <IconSettings size={18} />,
        path: companyProjectSettingsPath(projectId),
      },
    ],
  },
];

// ─── Company-level nav ────────────────────────────────────────────────────────

const buildCompanyNavGroups = ({
  workersPage,
  companyPages,
}: {
  workersPage: boolean;
  companyPages: boolean;
}): NavGroup[] => [
  {
    items: [
      { label: 'Projects', icon: <IconLayoutGrid size={18} />, path: companyProjectsPath() },
      ...(companyPages ? [{ label: 'Pages', icon: <IconBrowser size={18} />, path: companyPagesPath() }] : []),
    ],
  },
  {
    label: 'Monitoring',
    items: [
      ...(workersPage ? [{ label: 'Workers', icon: <IconCpu size={18} />, path: companyWorkersPath() }] : []),
      { label: 'Analytics', icon: <IconChartBar size={18} />, path: companyAnalyticsPath(), adminOnly: true },
      {
        label: 'Sessions & Runs',
        icon: <IconTerminal2 size={18} />,
        path: companySessionsPath(),
        adminOnly: true,
      },
    ],
  },
  {
    label: 'Library',
    items: [
      {
        label: 'Company templates',
        icon: <IconBuildingCommunity size={18} />,
        path: companyTemplatesPath(),
        ownsPrefixes: [COMPANY_TEMPLATE_PREFIX],
      },
      {
        label: 'Community templates',
        icon: <IconTemplate size={18} />,
        path: templatesPath(),
        tourId: 'nav-templates',
      },
      { label: 'Docs', icon: <IconBook size={18} />, path: docsPath(), external: true },
    ],
  },
  {
    label: 'Admin',
    items: [
      { label: 'Assets', icon: <IconFiles size={18} />, path: companyAssetsPath(), adminOnly: true },
      { label: 'Members', icon: <IconUsers size={18} />, path: companyMembersPath() },
      // Sign-in methods moved into Settings as its Access tab; one entry now.
      { label: 'Settings', icon: <IconSettings size={18} />, path: companySettingsPath() },
    ],
  },
];

// ─── Company rail (Slack-style workspace switcher) ───────────────────────────
// A narrow strip left of the sidebar, rendered ONLY for people who belong to
// more than one company — a single-company user should never see tenancy chrome
// at all. Each company is one square linking to its projects; the current one is
// marked. The link names the company, so Cmd/Ctrl+click opens it in a new tab and
// leaves this one in the company it is on.
//
// Past a handful of squares the rail keeps the pinned, then the recent, then the
// person's own workspaces. Past a handful, or once an agency gives the person its
// clients, a searchable picker lists every workspace: pinned and recent first, the
// agency's clients grouped under the agency (docs/design/agency-partners.md §6.5).

const RAIL_TILE_LIMIT = 6;
const RECENT_LIMIT = 5;

type CurrentUserAgency = CurrentUser['agencies'][number];

interface WorkspaceGroup {
  key: string;
  label: string;
  memberships: Membership[];
}

const byCompanyName = (a: Membership, b: Membership) =>
  a.company.name.localeCompare(b.company.name, undefined, { sensitivity: 'base' });

const isPinned = (membership: Membership) => membership.pinnedAt != null;

const openedAt = (membership: Membership) => (membership.lastOpenedAt ? Date.parse(membership.lastOpenedAt) : 0);

const agencyName = (agencies: CurrentUserAgency[], id: number) =>
  agencies.find((agency) => agency.id === id)?.name ?? 'Partner agency';

function pinnedWorkspaces(memberships: Membership[]): Membership[] {
  return memberships.filter(isPinned).sort(byCompanyName);
}

function recentWorkspaces(memberships: Membership[]): Membership[] {
  return memberships
    .filter((membership) => !isPinned(membership) && membership.lastOpenedAt != null)
    .sort((a, b) => openedAt(b) - openedAt(a))
    .slice(0, RECENT_LIMIT);
}

function groupWorkspaces(memberships: Membership[], agencies: CurrentUserAgency[]): WorkspaceGroup[] {
  const own = memberships.filter((membership) => membership.agencyId == null);
  const byAgency = new Map<number, Membership[]>();
  memberships.forEach((membership) => {
    if (membership.agencyId == null) return;
    byAgency.set(membership.agencyId, [...(byAgency.get(membership.agencyId) ?? []), membership]);
  });
  const agencyGroups = [...byAgency.entries()]
    .map(([id, rows]) => ({ key: `agency-${id}`, label: agencyName(agencies, id), memberships: rows }))
    .sort((a, b) => a.label.localeCompare(b.label, undefined, { sensitivity: 'base' }));

  return [...(own.length > 0 ? [{ key: 'own', label: 'Your workspaces', memberships: own }] : []), ...agencyGroups];
}

function pickerGroups(memberships: Membership[], agencies: CurrentUserAgency[]): WorkspaceGroup[] {
  const pinned = pinnedWorkspaces(memberships);
  const recent = recentWorkspaces(memberships);
  const rest = memberships.filter((membership) => !isPinned(membership) && !recent.includes(membership));

  return [
    ...(pinned.length > 0 ? [{ key: 'pinned', label: 'Pinned', memberships: pinned }] : []),
    ...(recent.length > 0 ? [{ key: 'recent', label: 'Recent', memberships: recent }] : []),
    ...groupWorkspaces(rest, agencies).map((group) => ({
      ...group,
      memberships: [...group.memberships].sort(byCompanyName),
    })),
  ];
}

function railTiles(memberships: Membership[], agencies: CurrentUserAgency[], currentCompanyId: number | null) {
  const own = memberships.filter((membership) => membership.agencyId == null);
  const tiles =
    memberships.length > RAIL_TILE_LIMIT
      ? [...new Set([...pinnedWorkspaces(memberships), ...recentWorkspaces(memberships), ...own])].slice(
          0,
          RAIL_TILE_LIMIT,
        )
      : groupWorkspaces(memberships, agencies).flatMap((group) => group.memberships);
  const current = memberships.find((membership) => membership.company.id === currentCompanyId);
  return current && !tiles.includes(current) ? [...tiles, current] : tiles;
}

const roleLabel = (membership: Membership) => MEMBERSHIP_ROLE_LABELS[membership.role] ?? membership.role;

function WorkspacePicker({
  memberships,
  agencies,
  currentCompanyId,
}: {
  memberships: Membership[];
  agencies: CurrentUserAgency[];
  currentCompanyId: number | null;
}) {
  const [opened, setOpened] = useState(false);
  const [search, setSearch] = useState('');

  const groups = pickerGroups(memberships, agencies);
  const query = search.trim().toLocaleLowerCase();
  const matches = (membership: Membership) =>
    membership.company.name.toLocaleLowerCase().includes(query) ||
    (membership.agencyId != null && agencyName(agencies, membership.agencyId).toLocaleLowerCase().includes(query));
  const visibleGroups = query
    ? groups
        .map((group) => ({ ...group, memberships: group.memberships.filter(matches) }))
        .filter((group) => group.memberships.length > 0)
    : groups;

  const handleClick = (event: React.MouseEvent) => {
    if (isModifiedClick(event)) return;
    setOpened(false);
  };

  const togglePin = (membership: Membership) => {
    router.patch(
      pinCompanyMembershipPath(membership.id),
      { pinned: !isPinned(membership) },
      { preserveScroll: true, preserveState: true },
    );
  };

  return (
    <Popover
      opened={opened}
      onChange={setOpened}
      onClose={() => setSearch('')}
      position="right-start"
      offset={10}
      shadow="md"
      trapFocus
    >
      <Popover.Target>
        <Tooltip label="All workspaces" position="right" withArrow disabled={opened}>
          <UnstyledButton
            className={classes.railItem}
            aria-label="Find a workspace"
            aria-expanded={opened}
            onClick={() => setOpened((value) => !value)}
          >
            <span className={classes.railTile}>
              <IconSearch size={15} />
            </span>
          </UnstyledButton>
        </Tooltip>
      </Popover.Target>
      <Popover.Dropdown className={classes.railPicker}>
        <div className={classes.swSearch}>
          <input
            className={classes.swSearchInput}
            type="text"
            placeholder="Search workspaces…"
            aria-label="Search workspaces"
            value={search}
            onChange={(event) => setSearch(event.currentTarget.value)}
            data-autofocus
          />
        </div>
        <div className={classes.railPickerList}>
          {visibleGroups.length === 0 && <div className={classes.railPickerEmpty}>No workspace matches</div>}
          {visibleGroups.map((group) => (
            <div key={group.key} role="group" aria-label={group.label} className={classes.railPickerGroup}>
              <span className={classes.dpLabel}>{group.label}</span>
              {group.memberships.map((membership) => {
                const isCurrent = membership.company.id === currentCompanyId;
                const pinned = isPinned(membership);
                const pinLabel = `${pinned ? 'Unpin' : 'Pin'} ${membership.company.name}`;
                return (
                  <div
                    key={membership.id}
                    className={`${classes.dpProjectRow} ${isCurrent ? classes.dpItemActive : ''}`}
                  >
                    <Link
                      href={companyProjectsPath({ company_slug: membership.company.slug })}
                      aria-label={`${membership.company.name} (${roleLabel(membership)})`}
                      aria-current={isCurrent ? 'true' : undefined}
                      className={classes.dpItemLink}
                      onClick={handleClick}
                    >
                      <div className={classes.dpIco}>
                        <span className={classes.dpIcoLetter}>{getInitials(membership.company.name)}</span>
                      </div>
                      <span className={classes.dpName}>{membership.company.name}</span>
                      <span className={classes.railPickerRole}>{roleLabel(membership)}</span>
                      {isCurrent && <IconCheck size={12} className={classes.dpCheck} />}
                    </Link>
                    <button
                      type="button"
                      className={`${classes.dpStar} ${pinned ? classes.dpStarOn : ''}`}
                      aria-label={pinLabel}
                      aria-pressed={pinned}
                      title={pinLabel}
                      onClick={(event) => {
                        event.preventDefault();
                        event.stopPropagation();
                        togglePin(membership);
                      }}
                    >
                      {pinned ? <IconPinFilled size={13} /> : <IconPin size={13} />}
                    </button>
                  </div>
                );
              })}
            </div>
          ))}
        </div>
      </Popover.Dropdown>
    </Popover>
  );
}

function CompanyRail({
  memberships,
  agencies,
  currentCompanyId,
  currentAgencySlug,
}: {
  memberships: Membership[];
  agencies: CurrentUserAgency[];
  currentCompanyId: number | null;
  currentAgencySlug: string | null;
}) {
  const tiles = railTiles(memberships, agencies, currentCompanyId);
  const withPicker =
    memberships.length > RAIL_TILE_LIMIT || memberships.some((membership) => membership.agencyId != null);

  return (
    <div className={classes.rail} role="navigation" aria-label="Switch company">
      {agencies.map((agency) => {
        const isCurrent = agency.slug === currentAgencySlug;
        return (
          <Tooltip key={`agency-${agency.id}`} label={`${agency.name} — agency console`} position="right" withArrow>
            <UnstyledButton
              component={Link}
              href={agencyDashboardPath(agency.slug)}
              className={`${classes.railItem} ${isCurrent ? classes.railItemActive : ''}`}
              aria-label={`${agency.name} (agency console)`}
              aria-current={isCurrent ? 'true' : undefined}
            >
              <span className={`${classes.railTile} ${classes.railTileAgency}`}>
                <IconBuildingCommunity size={16} />
              </span>
            </UnstyledButton>
          </Tooltip>
        );
      })}
      {agencies.length > 0 && tiles.length > 0 && <span className={classes.railDivider} aria-hidden="true" />}
      {tiles.map((membership) => {
        const isCurrent = membership.company.id === currentCompanyId;
        const role = roleLabel(membership);

        return (
          <Tooltip key={membership.id} label={`${membership.company.name} — ${role}`} position="right" withArrow>
            <UnstyledButton
              component={Link}
              href={companyProjectsPath({ company_slug: membership.company.slug })}
              className={`${classes.railItem} ${isCurrent ? classes.railItemActive : ''}`}
              aria-label={`${membership.company.name} (${role})`}
              aria-current={isCurrent ? 'true' : undefined}
            >
              <span className={classes.railTile}>{getInitials(membership.company.name)}</span>
            </UnstyledButton>
          </Tooltip>
        );
      })}
      {withPicker && (
        <WorkspacePicker memberships={memberships} agencies={agencies} currentCompanyId={currentCompanyId} />
      )}
    </div>
  );
}

// ─── "Connect an agent" nudge ────────────────────────────────────────────────
// Onboarding skips the agent step for a user who is a viewer in every company.
// If they are later given a role that can run things, onboarding never re-runs,
// so without this they just find empty agent pickers with no explanation.

function AgentSetupNudge({ collapsed }: { collapsed: boolean }) {
  const label = 'Connect an agent to start running workflows';

  if (collapsed) {
    return (
      <Tooltip label={label} position="right" withArrow>
        <UnstyledButton
          component={Link}
          href={profilePath()}
          aria-label={label}
          className={classes.agentNudgeCollapsed}
          data-tour="agent-nudge"
        >
          <IconAlertTriangle size={16} />
        </UnstyledButton>
      </Tooltip>
    );
  }

  return (
    <UnstyledButton component={Link} href={profilePath()} className={classes.agentNudge} data-tour="agent-nudge">
      <IconAlertTriangle size={15} className={classes.agentNudgeIcon} />
      <span className={classes.agentNudgeText}>{label}</span>
    </UnstyledButton>
  );
}

// ─── AI Builder sidebar banner (AC11) ────────────────────────────────────────

const AI_BUILDER_NEEDS_AGENT = 'Connect an agent first';

interface AiBannerProps {
  collapsed: boolean;
  projectId?: string | null;
  /** AI Builder runs on the member's own agent, so it waits until one is connected. */
  needsAgent: boolean;
}

function AiBanner({ collapsed, projectId, needsAgent }: AiBannerProps) {
  // The builder is project-scoped (its sessions, assets and tools all hang off a
  // project), so there is no company-level builder route to send a project-less
  // visitor to — company context routes to the project list to pick one first.
  const handleClick = () => {
    router.visit(projectId ? companyProjectAixleBuilderPath(projectId) : companyProjectsPath());
  };

  if (collapsed) {
    return (
      <div className={classes.aiBannerCollapsed}>
        <Tooltip
          label={needsAgent ? `AI Builder: ${AI_BUILDER_NEEDS_AGENT.toLowerCase()}` : 'AI Builder'}
          position="right"
          withArrow
        >
          <UnstyledButton
            onClick={handleClick}
            aria-label="AI Builder"
            className={classes.aiBannerIcon}
            disabled={needsAgent}
          >
            <IconWand size={16} />
          </UnstyledButton>
        </Tooltip>
      </div>
    );
  }

  return (
    <div className={classes.aiBanner}>
      <div className={classes.aiBannerCard}>
        <button type="button" onClick={handleClick} className={classes.aiBannerCta} disabled={needsAgent}>
          <IconSparkles size={13} />
          <span>Build with AI</span>
        </button>
        <div className={classes.aiBannerCap}>
          {needsAgent ? AI_BUILDER_NEEDS_AGENT : 'Tasks, boards, and workflows — from one prompt.'}
        </div>
      </div>
    </div>
  );
}

// ─── SidebarNav ───────────────────────────────────────────────────────────────

function wrapTourGroups(items: NavItem[], elements: React.ReactNode[]): React.ReactNode[] {
  const out: React.ReactNode[] = [];
  items.forEach((item, index) => {
    if (!item.tourGroup) {
      out.push(elements[index]);
      return;
    }
    if (items[index - 1]?.tourGroup === item.tourGroup) return;
    let end = index;
    while (items[end + 1]?.tourGroup === item.tourGroup) end += 1;
    out.push(
      <div key={item.tourGroup} data-tour={item.tourGroup}>
        {elements.slice(index, end + 1)}
      </div>,
    );
  });
  return out;
}

interface SidebarNavProps {
  groups: NavGroup[];
  collapsed: boolean;
  isAdmin: boolean;
  collapsedGroups: Set<string>;
  toggleGroup: (label: string) => void;
  onNavigate?: () => void;
}

function SidebarNav({ groups, collapsed, isAdmin, collapsedGroups, toggleGroup, onNavigate }: SidebarNavProps) {
  // Read the path from Inertia, not `window.location`. AuthLayout is a
  // persistent layout for project pages, so the sidebar can survive a visit
  // without re-rendering — reading `window.location.pathname` at render time
  // left the active highlight pointing at the previous page.
  const currentPath = usePage().url.split('?')[0];

  return (
    <>
      {groups.map((group, groupIdx) => {
        const visibleItems = group.items.filter((item) => !item.adminOnly || isAdmin);
        if (visibleItems.length === 0) return null;

        // In the icon rail, groups always show every icon — there's no room for a
        // label to click, so per-group collapse only applies to the expanded sidebar.
        const groupCollapsed = !collapsed && group.label !== undefined && collapsedGroups.has(group.label);

        return (
          <Fragment key={groupIdx}>
            {group.label && (
              <button
                type="button"
                data-ph-unmask
                onClick={() => toggleGroup(group.label as string)}
                aria-expanded={!groupCollapsed}
                className={`${classes.navGroupLabel} ${collapsed ? classes.navGroupLabelCollapsed : ''}`}
              >
                <span>{group.label}</span>
                <IconChevronDown
                  size={12}
                  className={`${classes.groupCaret} ${groupCollapsed ? classes.groupCaretCollapsed : ''}`}
                />
              </button>
            )}
            {!groupCollapsed &&
              wrapTourGroups(
                visibleItems,
                visibleItems.map((item, itemIdx) => {
                  const isActive = isNavItemActive(item, currentPath, visibleItems);
                  const isOverview = groupIdx === 0 && itemIdx === 0 && !group.label;
                  const LinkEl = item.external ? 'a' : Link;
                  const newTabProps = item.external ? { target: '_blank', rel: 'noopener noreferrer' } : {};

                  if (collapsed) {
                    const iconEl = <span className={classes.navItemIconCollapsed}>{item.icon}</span>;
                    return (
                      <Tooltip key={item.path} label={item.label} position="right" withArrow>
                        <LinkEl
                          href={item.path}
                          {...newTabProps}
                          onClick={onNavigate}
                          {...phName(`nav_${phSlug(item.label)}`)}
                          aria-label={item.label}
                          aria-current={isActive ? 'page' : undefined}
                          data-tour={item.tourId}
                          className={[
                            isOverview ? classes.navOverview : classes.navItem,
                            isOverview ? classes.navOverviewCollapsed : classes.navItemCollapsed,
                            isActive ? (isOverview ? classes.navOverviewActive : classes.navItemActive) : '',
                          ].join(' ')}
                        >
                          {iconEl}
                        </LinkEl>
                      </Tooltip>
                    );
                  }

                  return (
                    <LinkEl
                      key={item.path}
                      href={item.path}
                      {...newTabProps}
                      onClick={onNavigate}
                      data-ph-unmask
                      {...phName(`nav_${phSlug(item.label)}`)}
                      aria-current={isActive ? 'page' : undefined}
                      data-tour={item.tourId}
                      className={[
                        isOverview ? classes.navOverview : classes.navItem,
                        isActive ? (isOverview ? classes.navOverviewActive : classes.navItemActive) : '',
                      ].join(' ')}
                    >
                      <span className={classes.navItemIcon}>{item.icon}</span>
                      <span className={classes.navItemLabel}>{item.label}</span>
                      {item.count ? (
                        <span className={classes.navItemCount} aria-label={`${item.count} open`}>
                          {item.count}
                        </span>
                      ) : null}
                    </LinkEl>
                  );
                }),
              )}
          </Fragment>
        );
      })}
    </>
  );
}

// ─── SidebarInbox ─────────────────────────────────────────────────────────────

// The person's Inbox, above the company or project menu because it belongs to neither
// (docs/design/notifications.md).
function SidebarInbox({ collapsed, onNavigate }: { collapsed: boolean; onNavigate?: () => void }) {
  const unreadCount = useInboxCount();
  const currentPath = usePage().url.split('?')[0];
  const path = notificationsPath();
  const isActive = currentPath === path;
  const label = unreadCount > 0 ? `Inbox, ${unreadCount} unread` : 'Inbox';
  const icon = (
    <span className={classes.inboxIcon}>
      <IconInbox size={16} />
      {collapsed && unreadCount > 0 && <span className={classes.inboxDot} data-testid="inbox-dot" />}
    </span>
  );

  return (
    <div className={`${classes.inboxArea} ${collapsed ? classes.inboxAreaCollapsed : ''}`}>
      <Tooltip label={label} position="right" withArrow disabled={!collapsed}>
        <Link
          href={path}
          onClick={onNavigate}
          aria-label={label}
          aria-current={isActive ? 'page' : undefined}
          className={[
            classes.navItem,
            collapsed ? classes.navItemCollapsed : '',
            isActive ? classes.navItemActive : '',
          ].join(' ')}
        >
          <span className={collapsed ? classes.navItemIconCollapsed : classes.navItemIcon}>{icon}</span>
          {!collapsed && <span className={classes.navItemLabel}>Inbox</span>}
          {!collapsed && unreadCount > 0 && <span className={classes.inboxBadge}>{inboxCountLabel(unreadCount)}</span>}
        </Link>
      </Tooltip>
    </div>
  );
}

// ─── SidebarWorkspaceSwitcher ─────────────────────────────────────────────────

const MEMBERSHIP_ROLE_LABELS: Record<Membership['role'], string> = {
  owner: 'Owner',
  admin: 'Admin',
  employee: 'Employee',
  viewer: 'Viewer',
};

interface SidebarWorkspaceSwitcherProps {
  collapsed: boolean;
  projects: SharedProject[];
  currentProjectId: string | null;
  companyName: string;
  context: 'project' | 'company';
  canCreateProject: boolean;
  onExpand: () => void;
}

function SidebarWorkspaceSwitcher({
  collapsed,
  projects,
  currentProjectId,
  companyName,
  context,
  canCreateProject,
  onExpand,
}: SidebarWorkspaceSwitcherProps) {
  const companySlug = useCompanySlug();
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [search, setSearch] = useState('');
  const [createModalOpened, setCreateModalOpened] = useState(false);

  const currentProject = currentProjectId ? (projects.find((p) => String(p.id) === currentProjectId) ?? null) : null;

  // Active-only + favorites first: IndexPage overwrites shared `projects` with
  // every state, and the switcher's contract is the everyday active set. Client
  // sort matches the projects grid so a star toggle reorders even when the
  // incoming array order is stale relative to `favorite` flags.
  const filteredProjects = useMemo(() => {
    const ordered = projects
      .filter((p) => p.state === 'active')
      .sort(
        (a, b) =>
          Number(b.favorite) - Number(a.favorite) || a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }),
      );

    if (!search.trim()) return ordered;
    const query = search.toLocaleLowerCase();
    return ordered.filter((p) => p.name.toLocaleLowerCase().includes(query));
  }, [search, projects]);

  const handleSwitcherClick = () => {
    if (collapsed) {
      onExpand();
    }
    setPopoverOpen((v) => !v);
  };

  // Project rows are real links, so the browser owns modifier-click (Cmd/Ctrl+click opens a
  // new tab) and the right-click "Open in new tab/window" menu; Inertia's Link leaves both
  // alone and only intercepts a plain left click for the same-tab visit. A modifier-click
  // leaves this tab where it is, so the popover stays open — only a plain click closes it.
  const handleProjectClick = (event: React.MouseEvent) => {
    if (isModifiedClick(event)) return;
    setPopoverOpen(false);
  };

  const handleAllProjectsClick = () => {
    setPopoverOpen(false);
    router.visit(companyProjectsPath());
  };

  const handleToggleFavorite = (project: SharedProject) => {
    const path = companyProjectFavoritePath(project.id, { company_slug: companySlug });
    const options = { preserveScroll: true, preserveState: true };

    if (project.favorite) {
      router.delete(path, options);
    } else {
      router.post(path, {}, options);
    }
  };

  const handleNewProject = () => {
    setPopoverOpen(false);
    setCreateModalOpened(true);
  };

  const displayName = currentProject ? currentProject.name : 'All Projects';
  const isCompanyContext = context === 'company';

  return (
    <div className={`${classes.swArea} ${collapsed ? classes.swAreaCollapsed : ''}`}>
      <Popover
        opened={popoverOpen && !collapsed}
        onChange={setPopoverOpen}
        onClose={() => setPopoverOpen(false)}
        closeOnClickOutside
        width="target"
        shadow="md"
        withArrow={false}
        offset={4}
        transitionProps={{ transition: 'pop', duration: 160 }}
      >
        <Popover.Target>
          <UnstyledButton
            className={[
              classes.swBtn,
              collapsed ? classes.swBtnCollapsed : '',
              popoverOpen ? classes.swBtnOpen : '',
            ].join(' ')}
            onClick={handleSwitcherClick}
          >
            {isCompanyContext ? (
              <div className={`${classes.swIco} ${classes.swIcoCompany} ${collapsed ? classes.swIcoCollapsed : ''}`}>
                <IconLayoutGrid size={14} style={{ color: 'var(--app-text-secondary)' }} />
              </div>
            ) : (
              <div className={`${classes.swIco} ${collapsed ? classes.swIcoCollapsed : ''}`}>
                <span className={classes.swIcoLetter}>{((currentProject?.name ?? 'P')[0] ?? 'P').toUpperCase()}</span>
              </div>
            )}
            <div className={`${classes.swText} ${collapsed ? classes.swTextCollapsed : ''}`}>
              <div className={classes.swName}>{displayName}</div>
              {/* Company identity now lives in the left rail (CompanyRail). */}
              <div className={classes.swSub}>{companyName}</div>
            </div>
            <IconChevronDown
              size={12}
              className={`${classes.swCaret} ${collapsed ? classes.swCaretCollapsed : ''} ${popoverOpen ? classes.swCaretOpen : ''}`}
            />
          </UnstyledButton>
        </Popover.Target>

        <Popover.Dropdown className={classes.swDropdown}>
          <div className={classes.swSearch}>
            <input
              className={classes.swSearchInput}
              type="text"
              placeholder="Search..."
              aria-label="Search projects"
              value={search}
              onChange={(e) => setSearch(e.currentTarget.value)}
            />
          </div>

          <div className={classes.swProjectsSection}>
            <span className={classes.dpLabel}>PROJECTS</span>
            <div className={classes.swProjectsList}>
              {filteredProjects.map((project, index) => {
                const isActive = String(project.id) === currentProjectId;
                const prev = filteredProjects[index - 1];
                const showDivider = Boolean(prev?.favorite && !project.favorite);
                const favoriteLabel = project.favorite
                  ? `Remove ${project.name} from favorites`
                  : `Add ${project.name} to favorites`;

                return (
                  <Fragment key={project.id}>
                    {showDivider && <div className={classes.dpSplit} role="separator" />}
                    <div className={`${classes.dpProjectRow} ${isActive ? classes.dpItemActive : ''}`}>
                      <Link
                        href={companyProjectPath(String(project.id))}
                        aria-current={isActive ? 'page' : undefined}
                        className={classes.dpItemLink}
                        onClick={handleProjectClick}
                      >
                        <div className={classes.dpIco}>
                          <span className={classes.dpIcoLetter}>{(project.name?.[0] ?? 'P').toUpperCase()}</span>
                        </div>
                        <span className={classes.dpName}>{project.name}</span>
                        {isActive && <IconCheck size={12} className={classes.dpCheck} />}
                      </Link>
                      <button
                        type="button"
                        className={`${classes.dpStar} ${project.favorite ? classes.dpStarOn : ''}`}
                        aria-label={favoriteLabel}
                        aria-pressed={project.favorite}
                        title={favoriteLabel}
                        onClick={(event) => {
                          event.preventDefault();
                          event.stopPropagation();
                          handleToggleFavorite(project);
                        }}
                      >
                        {project.favorite ? <IconStarFilled size={13} /> : <IconStar size={13} />}
                      </button>
                    </div>
                  </Fragment>
                );
              })}
            </div>
          </div>

          <div className={classes.swSection}>
            <span className={classes.dpLabel}>ADMIN</span>
            <UnstyledButton
              className={`${classes.dpItem} ${isCompanyContext ? classes.dpItemActiveCo : ''}`}
              onClick={handleAllProjectsClick}
            >
              <div className={`${classes.dpIco} ${classes.dpIcoCompany}`}>
                <IconLayoutGrid size={14} style={{ color: 'var(--app-text-secondary)' }} />
              </div>
              <span className={classes.dpName}>All Projects</span>
              {isCompanyContext && <IconCheck size={12} className={classes.dpCheck} />}
            </UnstyledButton>
          </div>

          {canCreateProject && (
            <div className={classes.dpFooter}>
              <button
                type="button"
                className={classes.dpNewProject}
                onClick={handleNewProject}
                aria-label="Create new project"
              >
                + New project
              </button>
            </div>
          )}
        </Popover.Dropdown>
      </Popover>

      <CreateProjectModal opened={createModalOpened} onClose={() => setCreateModalOpened(false)} />
    </div>
  );
}

// ─── SidebarUserFooter ────────────────────────────────────────────────────────

// Tour B (a viewer's) runs nothing, so nothing can block it. Tour A installs the
// Hello Flow template and runs it with the member's own agent.
function productTourBlocker(tour: NonNullable<CurrentUser['productTour']>, connectedAgents: number): string | null {
  if (tour.variant === 'b') return null;
  if (!tour.helloFlowAvailable) return 'The starter template is not available here';
  if (connectedAgents === 0) return 'Connect an agent first';
  return null;
}

interface SidebarUserFooterProps {
  userName: string;
  /** The agencies whose console the person may open. */
  agencies: CurrentUserAgency[];
  collapsed: boolean;
  feedbackEnabled: boolean;
  dashboardViewer: boolean;
  /** Absent while the product tour is off; `blockedBy` says why it cannot start yet. */
  productTour: { start: () => void; blockedBy: string | null; resumable: boolean } | null;
}

function SidebarUserFooter({
  userName,
  agencies,
  collapsed,
  feedbackEnabled,
  dashboardViewer,
  productTour,
}: SidebarUserFooterProps) {
  const [feedbackOpened, { open: openFeedback, close: closeFeedback }] = useDisclosure(false);

  // The product tour opens the menu to show what is in it, and closes it again.
  const [menuOpened, setMenuOpened] = useState(false);
  useEffect(() => {
    const open = () => setMenuOpened(true);
    const close = () => setMenuOpened(false);
    window.addEventListener(TOUR_EVENTS.openUserMenu, open);
    window.addEventListener(TOUR_EVENTS.closeUserMenu, close);
    return () => {
      window.removeEventListener(TOUR_EVENTS.openUserMenu, open);
      window.removeEventListener(TOUR_EVENTS.closeUserMenu, close);
    };
  }, []);

  return (
    <div className={`${classes.navFoot} ${collapsed ? classes.navFootCollapsed : ''}`}>
      <Menu position="top-start" width={200} shadow="md" opened={menuOpened} onChange={setMenuOpened}>
        <Menu.Target>
          <UnstyledButton className={`${classes.userRow} ${collapsed ? classes.userRowCollapsed : ''}`}>
            <Tooltip label={userName} position="right" withArrow disabled={!collapsed}>
              <div className={`${classes.userAvatar} ${collapsed ? classes.userAvatarCollapsed : ''}`}>
                <span className={classes.userAvatarInitials}>{getInitials(userName)}</span>
              </div>
            </Tooltip>
            <span className={`${classes.userName} ${collapsed ? classes.userNameCollapsed : ''}`}>{userName}</span>
            <IconChevronDown
              size={12}
              className={`${classes.userCaret} ${collapsed ? classes.userCaretCollapsed : ''}`}
            />
          </UnstyledButton>
        </Menu.Target>
        <Menu.Dropdown data-tour="user-menu">
          <Menu.Item component={Link} href="/profile" leftSection={<IconUser size={16} />}>
            My Profile
          </Menu.Item>
          {agencies.map((agency) => (
            <Menu.Item
              key={agency.id}
              component={Link}
              href={agencyConsolePath(agency.slug)}
              leftSection={<IconBuildingCommunity size={16} />}
            >
              {agency.name} console
            </Menu.Item>
          ))}
          {agencies.length > 0 && (
            <Menu.Item component={Link} href={attentionPath()} leftSection={<IconAlertCircle size={16} />}>
              Needs attention
            </Menu.Item>
          )}
          {dashboardViewer && (
            // A full page load: /dashboard is not an Inertia page.
            <Menu.Item component="a" href={dashboardPath()} leftSection={<IconChartBar size={16} />}>
              Platform dashboard
            </Menu.Item>
          )}
          {feedbackEnabled && (
            <Menu.Item leftSection={<IconMessage size={16} />} onClick={openFeedback}>
              Send feedback
            </Menu.Item>
          )}
          {productTour && (
            <Menu.Item
              leftSection={<IconRoute size={16} />}
              onClick={productTour.start}
              disabled={productTour.blockedBy !== null}
            >
              {productTour.resumable ? 'Continue product tour' : 'Start product tour'}
              {productTour.blockedBy && <div className={classes.menuItemHint}>{productTour.blockedBy}</div>}
            </Menu.Item>
          )}
          <Menu.Divider />
          <Menu.Item leftSection={<IconLogout size={16} />} onClick={handleLogout}>
            Sign Out
          </Menu.Item>
        </Menu.Dropdown>
      </Menu>
      {feedbackEnabled && <FeedbackModal opened={feedbackOpened} onClose={closeFeedback} />}
    </div>
  );
}

// ─── AppSidebar ───────────────────────────────────────────────────────────────

type SidebarContext = 'project' | 'company' | 'agency';

interface AppSidebarProps {
  projectId?: string | null;
  currentTab?: string;
  context?: SidebarContext;
  /** Set on the agency console: the sidebar shows the agency's sections instead of a workspace's. */
  agency?: SidebarAgency | null;
  projects?: SharedProject[];
  currentProjectId?: string | null;
  permissions?: SharedPermissions;
}

function SidebarAgencyHeader({ agency, collapsed }: { agency: SidebarAgency; collapsed: boolean }) {
  return (
    <div className={`${classes.swArea} ${collapsed ? classes.swAreaCollapsed : ''}`}>
      <div className={`${classes.swBtn} ${classes.swStatic} ${collapsed ? classes.swBtnCollapsed : ''}`}>
        <div className={`${classes.swIco} ${classes.swIcoCompany} ${collapsed ? classes.swIcoCollapsed : ''}`}>
          <IconBuildingCommunity size={14} style={{ color: 'var(--app-text-secondary)' }} />
        </div>
        <div className={`${classes.swText} ${collapsed ? classes.swTextCollapsed : ''}`}>
          <div className={classes.swName}>{agency.name}</div>
          <div className={classes.swSub}>
            {agency.state === 'suspended' ? 'Agency console · suspended' : 'Agency console'}
          </div>
        </div>
      </div>
    </div>
  );
}

function SidebarContent({
  projectId,
  context,
  agency,
  projects,
  currentProjectId,
  permissions,
  collapsed,
  onExpand,
  toggleCollapsed,
  onNavigate,
}: {
  projectId?: string | null;
  context: SidebarContext;
  agency?: SidebarAgency | null;
  projects: SharedProject[];
  currentProjectId: string | null;
  permissions?: SharedPermissions;
  collapsed: boolean;
  onExpand: () => void;
  toggleCollapsed: () => void;
  onNavigate?: () => void;
}) {
  const { currentUser, settings, projectPages } = usePage<SharedProps>().props;
  const isAdmin = permissions?.isAdmin ?? false;
  const companyName = currentUser?.currentCompany?.name ?? '';

  const externalRunners = useFeatureFlag('externalRunners');
  const inAgency = context === 'agency' && agency != null;
  const navGroups = inAgency
    ? buildAgencyNavGroups(agency.slug)
    : context === 'project' && projectId
      ? buildProjectNavGroups(projectId, {
          externalRunners,
          pages: projectPages ?? { available: false, openReviews: 0 },
        })
      : buildCompanyNavGroups({
          workersPage: settings?.workersPage ?? false,
          companyPages: settings?.companyPages ?? false,
        });

  const [collapsedGroups, setCollapsedGroups] = useState<Set<string>>(() => readCollapsedGroups());
  useEffect(() => {
    const expandGroups = () => {
      setCollapsedGroups(new Set());
      writeCollapsedGroups(new Set());
    };
    window.addEventListener(EXPAND_SIDEBAR_EVENT, expandGroups);
    return () => window.removeEventListener(EXPAND_SIDEBAR_EVENT, expandGroups);
  }, []);

  const productTourEnabled = useFeatureFlag('productTour');
  const { start: startProductTour, resume: resumeProductTour, paused: pausedTour } = useProductTour();
  const tour = currentUser?.productTour ?? null;
  const resumable = pausedTour?.variant === tour?.variant;
  const productTour =
    productTourEnabled && tour
      ? {
          start: resumable ? resumeProductTour : () => startProductTour(tour.variant),
          blockedBy: productTourBlocker(tour, currentUser?.configuredAgents.length ?? 0),
          resumable,
        }
      : null;
  const toggleGroup = useCallback((label: string) => {
    setCollapsedGroups((prev) => {
      const next = new Set(prev);
      if (next.has(label)) {
        next.delete(label);
      } else {
        next.add(label);
      }
      writeCollapsedGroups(next);
      return next;
    });
  }, []);

  return (
    <>
      {inAgency ? (
        <SidebarAgencyHeader agency={agency} collapsed={collapsed} />
      ) : (
        <SidebarWorkspaceSwitcher
          collapsed={collapsed}
          projects={projects}
          currentProjectId={currentProjectId}
          companyName={companyName}
          context={context === 'project' ? 'project' : 'company'}
          canCreateProject={permissions?.canWrite ?? true}
          onExpand={onExpand}
        />
      )}

      <SidebarInbox collapsed={collapsed} onNavigate={onNavigate} />

      <ScrollArea className={classes.scrollArea} type="never" data-tour="sidebar-nav">
        <SidebarNav
          groups={navGroups}
          collapsed={collapsed}
          isAdmin={isAdmin}
          collapsedGroups={collapsedGroups}
          toggleGroup={toggleGroup}
          onNavigate={onNavigate}
        />
      </ScrollArea>

      {!inAgency && currentUser?.needsAgentSetup && <AgentSetupNudge collapsed={collapsed} />}

      {!inAgency && (
        <AiBanner
          collapsed={collapsed}
          projectId={projectId}
          needsAgent={(currentUser?.configuredAgents.length ?? 0) === 0}
        />
      )}

      <div className={`${classes.collapseRow} ${collapsed ? classes.collapseRowCollapsed : ''}`}>
        <ColorSchemeToggle className={classes.collapseBtn} tooltipPosition={collapsed ? 'right' : 'top'} />
        <UnstyledButton
          onClick={toggleCollapsed}
          className={classes.collapseBtn}
          aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
        >
          <IconLayoutSidebar size={16} />
        </UnstyledButton>
      </div>

      {currentUser && (
        <SidebarUserFooter
          userName={currentUser.name}
          agencies={currentUser.agencies ?? []}
          collapsed={collapsed}
          feedbackEnabled={settings?.feedbackEnabled ?? false}
          dashboardViewer={currentUser.dashboardViewer}
          productTour={productTour}
        />
      )}
    </>
  );
}

export const AppSidebar = ({
  projectId,
  context: propContext,
  agency = null,
  projects: propProjects,
  currentProjectId: propCurrentProjectId,
  permissions: propPermissions,
}: AppSidebarProps) => {
  const { projects: pageProjects = [], permissions: pagePermissions, currentUser } = usePage<SharedProps>().props;
  // The rail is the only tenancy chrome a single-company user must never see.
  const memberships = currentUser?.memberships ?? [];
  const agencies = currentUser?.agencies ?? [];
  const inAgency = agency != null;
  const currentCompanyId = inAgency ? null : (currentUser?.currentCompany?.id ?? null);
  const currentCompanyName = inAgency ? agency.name : (currentUser?.currentCompany?.name ?? '');
  const showRail = memberships.length > 1 || agencies.length > 0;

  const projects = propProjects ?? pageProjects;
  const permissions = propPermissions ?? pagePermissions;
  const context: SidebarContext = inAgency ? 'agency' : (propContext ?? (projectId ? 'project' : 'company'));
  const currentProjectId = propCurrentProjectId ?? projectId ?? null;

  const [collapsed, setCollapsed] = useState(() => {
    try {
      return localStorage.getItem(STORAGE_KEY) === 'true';
    } catch {
      return false;
    }
  });
  const isMobile = useMediaQuery('(max-width: 768px)');
  const [drawerOpened, { open: openDrawer, close: closeDrawer }] = useDisclosure(false);
  const width = collapsed ? SIDEBAR_COLLAPSED_WIDTH : SIDEBAR_WIDTH;

  const toggleCollapsed = useCallback(() => {
    setCollapsed((prev) => {
      const next = !prev;
      try {
        localStorage.setItem(STORAGE_KEY, String(next));
      } catch {
        // localStorage unavailable (private browsing, quota exceeded)
      }
      return next;
    });
  }, []);

  const onExpand = useCallback(() => {
    setCollapsed(false);
    try {
      localStorage.setItem(STORAGE_KEY, 'false');
    } catch {
      // localStorage unavailable
    }
  }, []);

  useEffect(() => {
    window.addEventListener(EXPAND_SIDEBAR_EVENT, onExpand);
    return () => window.removeEventListener(EXPAND_SIDEBAR_EVENT, onExpand);
  }, [onExpand]);

  if (isMobile) {
    return (
      <>
        <div className={classes.mobileBar}>
          <UnstyledButton onClick={openDrawer} className={classes.mobileToggle} aria-label="Open navigation">
            <IconMenu2 size={20} />
          </UnstyledButton>
          <span className={classes.mobileBarTitle}>{currentCompanyName}</span>
        </div>
        <Drawer
          opened={drawerOpened}
          onClose={closeDrawer}
          size={SIDEBAR_WIDTH}
          padding={0}
          withCloseButton={false}
          styles={{
            body: {
              padding: 0,
              height: '100%',
              backgroundColor: 'var(--app-bg-paper)',
              display: 'flex',
              flexDirection: 'column',
            },
          }}
        >
          <SidebarContent
            projectId={projectId}
            context={context}
            agency={agency}
            projects={projects}
            currentProjectId={currentProjectId}
            permissions={permissions}
            collapsed={false}
            onExpand={() => {}}
            toggleCollapsed={() => {}}
            onNavigate={closeDrawer}
          />
        </Drawer>
      </>
    );
  }

  return (
    <div className={classes.shell}>
      {showRail && (
        <CompanyRail
          memberships={memberships}
          agencies={agencies}
          currentCompanyId={currentCompanyId}
          currentAgencySlug={agency?.slug ?? null}
        />
      )}
      <nav
        className={`${classes.root} ${collapsed ? classes.rootCollapsed : ''}`}
        style={{ width, minWidth: width }}
        aria-label={
          context === 'project' ? 'Project navigation' : inAgency ? 'Agency navigation' : 'Workspace navigation'
        }
      >
        <SidebarContent
          projectId={projectId}
          context={context}
          agency={agency}
          projects={projects}
          currentProjectId={currentProjectId}
          permissions={permissions}
          collapsed={collapsed}
          onExpand={onExpand}
          toggleCollapsed={toggleCollapsed}
        />
      </nav>
    </div>
  );
};
