import '@testing-library/jest-dom/vitest';

import { router } from '@inertiajs/react';
import type { ReactElement } from 'react';
import { beforeEach, describe, expect, it } from 'vitest';

import type { Membership } from '@/types/generated';
import { act, buildSharedProps, renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { EXPAND_SIDEBAR_EVENT, ProductTourProvider, TOUR_EVENTS } from 'shared/lib/productTour';
import { companyProjectsPath } from 'shared/routes';

import { AppSidebar } from './AppSidebar';
import type { SharedProject } from './types';

const projects: SharedProject[] = [
  { id: 7, name: 'Aurora Platform', slug: 'aurora-platform', state: 'active', favorite: false },
  { id: 8, name: 'Borealis Pipeline', slug: 'borealis-pipeline', state: 'active', favorite: false },
];

describe('AppSidebar', () => {
  // The collapse toggle persists to localStorage, which jsdom keeps for the whole
  // file — clear it so a collapsing test cannot decide the next test's layout.
  beforeEach(() => localStorage.clear());

  it('links to the Inbox with the unread count, capped at 99+', () => {
    const { unmount } = renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { inbox: { unreadCount: 3, stream: 'signed' } },
    });
    const inbox = screen.getByRole('link', { name: 'Inbox, 3 unread' });
    expect(inbox).toHaveAttribute('href', '/notifications');
    expect(within(inbox).getByText('3')).toBeInTheDocument();
    unmount();

    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { inbox: { unreadCount: 100, stream: 'signed' } },
    });
    expect(within(screen.getByRole('link', { name: 'Inbox, 100 unread' })).getByText('99+')).toBeInTheDocument();
  });

  it('renders company-level navigation with the user footer name and company name', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: {
        currentUser: {
          id: 1,
          email: 'nova@example.com',
          name: 'Nova Stargazer',
          state: 'active',
          position: null,
          preferredAgentLanguage: 'en',
          selectedAgents: [],
          onboardingState: 'completed',
          onboardingCompletedAt: null,
          defaultAgentRuntime: null,
          configuredAgents: [],
          agentCredentials: [],
          currentRole: 'admin',
          currentCompany: {
            id: 1,
            name: 'Globex Labs',
            slug: 'globex-labs',
            emailDomain: 'example.com',
            logoUrl: null,
            primaryColor: null,
            secondaryColor: null,
          },
          memberships: [
            {
              id: 1,
              role: 'admin',
              state: 'active',
              company: {
                id: 1,
                name: 'Globex Labs',
                slug: 'globex-labs',
                emailDomain: 'example.com',
                logoUrl: null,
                primaryColor: null,
                secondaryColor: null,
              },
            },
          ],
        },
      },
    });

    // Top-level company nav links are present.
    expect(screen.getByRole('link', { name: 'Projects' })).toHaveAttribute('href', '/company/projects');
    expect(screen.getByRole('link', { name: 'Members' })).toBeInTheDocument();

    // The workspace switcher shows "All Projects" (no current project) + company name.
    expect(screen.getByText('All Projects')).toBeInTheDocument();
    expect(screen.getByText('Globex Labs')).toBeInTheDocument();

    // User footer renders the current user's name.
    expect(screen.getByText('Nova Stargazer')).toBeInTheDocument();
  });

  it('hides admin-only links when the viewer is not an admin', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { permissions: { isAdmin: false, canManageMembers: false, canManageProjects: false } },
    });

    // Non-admin keeps non-restricted items.
    expect(screen.getByRole('link', { name: 'Projects' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Members' })).toBeInTheDocument();

    // Admin-only items must not be rendered.
    expect(screen.queryByRole('link', { name: 'Assets' })).not.toBeInTheDocument();
  });

  it('lists Workers for every member where we host, and nowhere else', () => {
    const { unmount } = renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: {
        permissions: { isAdmin: false, canManageMembers: false, canManageProjects: false },
        settings: { ...buildSharedProps().settings, workersPage: true },
      },
    });
    expect(screen.getByRole('link', { name: 'Workers' })).toBeInTheDocument();
    unmount();

    renderAuthedPage(<AppSidebar context="company" projects={projects} />);
    expect(screen.queryByRole('link', { name: 'Workers' })).not.toBeInTheDocument();
  });

  it('offers the shared pages of the company only where the server says so', () => {
    const { unmount } = renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { settings: { ...buildSharedProps().settings, companyPages: true } },
    });
    expect(screen.getByRole('link', { name: 'Pages' })).toHaveAttribute('href', '/company/pages');
    unmount();

    renderAuthedPage(<AppSidebar context="company" projects={projects} />);
    expect(screen.queryByRole('link', { name: 'Pages' })).not.toBeInTheDocument();
  });

  it('shows admin-only links when the viewer is an admin', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { permissions: { isAdmin: true, canManageMembers: true, canManageProjects: true } },
    });

    expect(screen.getByRole('link', { name: 'Assets' })).toBeInTheDocument();
  });

  it("marks Company templates, not Community templates, on a company template's page", () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      url: '/templates/company--acme/weekly-digest',
    });

    expect(screen.getByRole('link', { name: 'Company templates' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'Community templates' })).not.toHaveAttribute('aria-current');
  });

  it('marks Community templates on a public template page', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, { url: '/templates/aixle/code-reviewer' });

    expect(screen.getByRole('link', { name: 'Community templates' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'Company templates' })).not.toHaveAttribute('aria-current');
  });

  it('lists Docs last in the Library group, opening the docs portal in a new tab', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    const docs = screen.getByRole('link', { name: 'Docs' });
    expect(docs).toHaveAttribute('href', '/docs');
    expect(docs).toHaveAttribute('target', '_blank');
    expect(docs).toHaveAttribute('rel', 'noopener noreferrer');
    expect(docs).not.toHaveAttribute('aria-current');

    const names = screen.getAllByRole('link').map((link) => link.textContent);
    expect(names.indexOf('Docs')).toBe(names.indexOf('Community templates') + 1);
  });

  it('keeps Docs reachable from the collapsed icon rail', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    await user.click(screen.getByRole('button', { name: 'Collapse sidebar' }));

    const docs = screen.getByRole('link', { name: 'Docs' });
    expect(docs).toHaveAttribute('href', '/docs');
    expect(docs).toHaveAttribute('target', '_blank');
  });

  it('marks Boards on any board page and Tasks on the Tasks list', () => {
    const sidebar = <AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />;
    const { unmount } = renderAuthedPage(sidebar, { url: '/company/projects/7/board/DEV?n=4' });

    expect(screen.getByRole('link', { name: 'Boards' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'Tasks' })).not.toHaveAttribute('aria-current');
    unmount();

    renderAuthedPage(sidebar, { url: '/company/projects/7/tasks?n=4' });

    expect(screen.getByRole('link', { name: 'Tasks' })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: 'Boards' })).not.toHaveAttribute('aria-current');
  });

  it('offers no Docs item in the project navigation', () => {
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    expect(screen.queryByRole('link', { name: 'Docs' })).not.toBeInTheDocument();
  });

  it('renders project-scoped navigation with project-prefixed hrefs in project context', () => {
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    // Project nav items appear and link under the project id.
    expect(screen.getByRole('link', { name: 'Overview' })).toHaveAttribute('href', '/company/projects/7/overview');
    expect(screen.getByRole('link', { name: 'Boards' })).toHaveAttribute('href', '/company/projects/7/board');
    expect(screen.getByRole('link', { name: 'Tasks' })).toHaveAttribute('href', '/company/projects/7/tasks');
    expect(screen.getByRole('link', { name: 'Triggers' })).toHaveAttribute('href', '/company/projects/7/triggers');
    expect(screen.getByRole('link', { name: 'Teams' })).toHaveAttribute('href', '/company/projects/7/teams');
    // Sessions and runs are one entry, pointing at the unified list.
    expect(screen.getByRole('link', { name: 'Sessions & Runs' })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions',
    );
    expect(screen.queryByRole('link', { name: 'Runs' })).not.toBeInTheDocument();

    // The switcher reflects the current project's name as the workspace title.
    expect(screen.getByText('Aurora Platform')).toBeInTheDocument();
  });

  it("links the project's Pages and Reviews, with the open reviews, only while pages are on", () => {
    const { unmount } = renderAuthedPage(
      <AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />,
    );
    expect(screen.queryByRole('link', { name: 'Pages' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />, {
      props: { projectPages: { available: true, openReviews: 3 } },
    });
    expect(screen.getByRole('link', { name: 'Pages' })).toHaveAttribute('href', '/company/projects/7/pages');
    expect(screen.getByRole('link', { name: /^Reviews/ })).toHaveAttribute('href', '/company/projects/7/reviews');
    expect(screen.getByLabelText('3 open')).toHaveTextContent('3');
  });

  it('lists the project Runners page only while externalRunners is on', () => {
    const { unmount } = renderAuthedPage(
      <AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />,
    );
    expect(screen.queryByRole('link', { name: 'Runners' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />, {
      props: { features: { externalRunners: true } },
    });
    expect(screen.getByRole('link', { name: 'Runners' })).toHaveAttribute('href', '/company/projects/7/runners');
  });

  // The switcher's project rows are real Inertia <Link>s; left alone, a click would trigger
  // the real Router.visit (which has no live page context under jsdom and throws). A
  // capture-phase preventDefault makes Inertia's shouldIntercept() bail out before visiting,
  // while React's synthetic onClick still fires.
  function suppressHardNavigation() {
    const handler = (e: Event) => e.preventDefault();
    document.addEventListener('click', handler, true);
    return () => document.removeEventListener('click', handler, true);
  }

  async function openSwitcher(user: ReturnType<typeof userEvent.setup>) {
    // The switcher button shows "All Projects" while no project is current.
    await user.click(screen.getByRole('button', { name: /All Projects/ }));
    return screen.findByRole('link', { name: /Borealis Pipeline/ });
  }

  // Rendering each project as a link is what buys the browser-native affordances the
  // switcher needs: Cmd/Ctrl+click into a new tab and a right-click "Open in new
  // tab/window" context menu. Both are the browser's job once there is an href.
  it('opens the workspace switcher and lists each project as a link to that project', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    const borealis = await openSwitcher(user);

    expect(borealis).toHaveAttribute('href', '/company/projects/8');
    expect(screen.getByRole('link', { name: /Aurora Platform/ })).toHaveAttribute('href', '/company/projects/7');
  });

  it('marks the current project link as the active page in the switcher', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    await user.click(screen.getByRole('button', { name: /Aurora Platform/ }));

    expect(await screen.findByRole('link', { name: /Aurora Platform/ })).toHaveAttribute('aria-current', 'page');
    expect(screen.getByRole('link', { name: /Borealis Pipeline/ })).not.toHaveAttribute('aria-current');
  });

  it('closes the switcher on a plain click, which navigates in the same tab', async () => {
    const restore = suppressHardNavigation();
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    const borealis = await openSwitcher(user);
    await user.click(borealis);

    expect(screen.queryByRole('link', { name: /Borealis Pipeline/ })).not.toBeInTheDocument();
    restore();
  });

  // A modifier-click opens the project in another tab and leaves this one where it was, so
  // dismissing the popover would hide a switcher that never switched.
  it('keeps the switcher open on a modifier-click, letting the browser open a new tab', async () => {
    const restore = suppressHardNavigation();
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    const borealis = await openSwitcher(user);
    await user.keyboard('{Meta>}');
    await user.click(borealis);
    await user.keyboard('{/Meta}');

    expect(screen.getByRole('link', { name: /Borealis Pipeline/ })).toBeInTheDocument();
    restore();
  });

  it('sends "Build with AI" to the current project\'s builder in project context', async () => {
    const user = userEvent.setup();
    renderWithAgent(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    expect(screen.getByText('Tasks, boards, and workflows — from one prompt.')).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: /Build with AI/ }));

    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/aixle_builder');
  });

  it('sends "Build with AI" to the project list when no project is selected', async () => {
    const user = userEvent.setup();
    renderWithAgent(<AppSidebar context="company" projects={projects} />);

    await user.click(screen.getByRole('button', { name: /Build with AI/ }));

    // The builder only exists under a project, so company context must pick one
    // first — never the routeless /company/aixle_builder.
    expect(router.visit).toHaveBeenCalledWith('/company/projects');
    expect(router.visit).not.toHaveBeenCalledWith('/company/aixle_builder');
  });

  it('keeps the builder reachable from the collapsed sidebar', async () => {
    const user = userEvent.setup();
    renderWithAgent(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    await user.click(screen.getByRole('button', { name: 'Collapse sidebar' }));

    // Collapsed, the banner shrinks to a single icon button labelled by its tooltip.
    await user.click(screen.getByRole('button', { name: 'AI Builder' }));

    expect(router.visit).toHaveBeenCalledWith('/company/projects/7/aixle_builder');
  });

  it('holds back "Build with AI" until an agent is connected, expanded and collapsed', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    expect(screen.getByRole('button', { name: /Build with AI/ })).toBeDisabled();
    expect(screen.getByText('Connect an agent first')).toBeInTheDocument();
    expect(screen.queryByText('Tasks, boards, and workflows — from one prompt.')).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Collapse sidebar' }));

    expect(screen.getByRole('button', { name: 'AI Builder' })).toBeDisabled();
  });

  it('signs out through the user footer menu', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: { currentUser: { ...buildUser(), name: 'Cassia Vega' } },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));
    const signOut = await screen.findByRole('menuitem', { name: 'Sign Out' });
    await user.click(signOut);

    expect(router.delete).toHaveBeenCalledWith('/logout');
  });

  it('opens and closes the user footer menu when the product tour asks', async () => {
    renderAuthedPage(<AppSidebar context="company" projects={[]} />);

    act(() => {
      window.dispatchEvent(new CustomEvent(TOUR_EVENTS.openUserMenu));
    });
    expect(await screen.findByRole('menuitem', { name: 'Sign Out' })).toBeInTheDocument();

    act(() => {
      window.dispatchEvent(new CustomEvent(TOUR_EVENTS.closeUserMenu));
    });
    await waitFor(() => expect(screen.queryByRole('menuitem', { name: 'Sign Out' })).not.toBeInTheDocument());
  });

  it('opens the feedback dialog from the user footer menu while feedback is configured', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: {
        currentUser: { ...buildUser(), name: 'Cassia Vega' },
        settings: { ...buildSharedProps().settings, feedbackEnabled: true },
      },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));
    await user.click(await screen.findByRole('menuitem', { name: 'Send feedback' }));

    expect(await screen.findByRole('dialog', { name: 'Send feedback' })).toBeInTheDocument();
  });

  it('offers no feedback item where nothing is configured to receive it', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: { currentUser: { ...buildUser(), name: 'Cassia Vega' } },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

    expect(await screen.findByRole('menuitem', { name: 'Sign Out' })).toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: 'Send feedback' })).not.toBeInTheDocument();
  });

  it('links a dashboard viewer to the platform dashboard from the user footer menu', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: { currentUser: { ...buildUser(), name: 'Cassia Vega', dashboardViewer: true } },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

    expect(await screen.findByRole('menuitem', { name: 'Platform dashboard' })).toHaveAttribute('href', '/dashboard');
  });

  it('offers no platform dashboard to anyone else', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: { currentUser: { ...buildUser(), name: 'Cassia Vega' } },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

    expect(await screen.findByRole('menuitem', { name: 'Sign Out' })).toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: 'Platform dashboard' })).not.toBeInTheDocument();
  });

  describe('Start product tour', () => {
    const tourUser = (overrides: Record<string, unknown> = {}) => ({
      ...buildUser(),
      configuredAgents: ['claude_code' as const],
      productTour: { variant: 'a' as const, aFinished: false, bFinished: false, helloFlowAvailable: true },
      ...overrides,
    });

    const renderWithTour = (currentUser: ReturnType<typeof tourUser>, productTour = true) =>
      renderAuthedPage(
        <ProductTourProvider initialPage={null} highlighter={{ show: () => {}, clear: () => {} }}>
          <AppSidebar context="company" projects={[]} />
        </ProductTourProvider>,
        { props: { currentUser, features: { productTour } } },
      );

    it('sits after Send feedback and starts the tour from the projects page', async () => {
      const user = userEvent.setup();
      renderWithTour(tourUser());

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));
      const items = await screen.findAllByRole('menuitem');
      expect(items.map((item) => item.textContent)).toEqual(['My Profile', 'Start product tour', 'Sign Out']);

      await user.click(screen.getByRole('menuitem', { name: 'Start product tour' }));

      expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
    });

    it('continues a paused tour from the page it was paused on', async () => {
      const user = userEvent.setup();
      localStorage.setItem(
        'product-tour',
        JSON.stringify({
          tour: {
            variant: 'a',
            stepId: 'a-install',
            projectId: null,
            runId: null,
            pausedAt: '/templates/aixle/hello-flow',
          },
          watched: null,
        }),
      );
      renderWithTour(tourUser());

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));
      await user.click(await screen.findByRole('menuitem', { name: 'Continue product tour' }));

      expect(router.visit).toHaveBeenCalledWith('/templates/aixle/hello-flow');
      localStorage.clear();
    });

    it('is disabled and says why while no agent is connected', async () => {
      const user = userEvent.setup();
      renderWithTour(tourUser({ configuredAgents: [] }));

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

      const item = await screen.findByRole('menuitem', { name: /Start product tour/ });
      expect(item).toBeDisabled();
      expect(within(item).getByText('Connect an agent first')).toBeInTheDocument();
    });

    it('is disabled where the starter template is not in the catalog', async () => {
      const user = userEvent.setup();
      renderWithTour(
        tourUser({ productTour: { variant: 'a', aFinished: false, bFinished: false, helloFlowAvailable: false } }),
      );

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

      expect(await screen.findByRole('menuitem', { name: /Start product tour/ })).toBeDisabled();
      expect(screen.getByText('The starter template is not available here')).toBeInTheDocument();
    });

    it('starts the viewer tour for a viewer, who needs neither an agent nor the template', async () => {
      const user = userEvent.setup();
      renderWithTour(
        tourUser({
          configuredAgents: [],
          productTour: { variant: 'b', aFinished: false, bFinished: false, helloFlowAvailable: false },
        }),
      );

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));
      await user.click(await screen.findByRole('menuitem', { name: 'Start product tour' }));

      expect(router.visit).toHaveBeenCalledWith(companyProjectsPath());
    });

    it('is not offered while the product tour is off', async () => {
      const user = userEvent.setup();
      renderWithTour(tourUser(), false);

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

      expect(await screen.findByRole('menuitem', { name: 'Sign Out' })).toBeInTheDocument();
      expect(screen.queryByRole('menuitem', { name: /Start product tour/ })).not.toBeInTheDocument();
    });
  });

  it('expands itself and every group when the tour asks', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);
    await user.click(screen.getByRole('button', { name: 'Work' }));
    await user.click(screen.getByRole('button', { name: 'Collapse sidebar' }));

    act(() => {
      window.dispatchEvent(new CustomEvent(EXPAND_SIDEBAR_EVENT));
    });

    expect(screen.getByRole('button', { name: 'Collapse sidebar' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Tasks' })).toBeInTheDocument();
  });

  it('toggles the collapsed state via the collapse button', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={projects} />);

    // Starts expanded -> button offers to collapse.
    const collapseBtn = screen.getByRole('button', { name: 'Collapse sidebar' });
    await user.click(collapseBtn);

    // After collapsing, the button flips to the expand affordance.
    expect(screen.getByRole('button', { name: 'Expand sidebar' })).toBeInTheDocument();
  });

  it('collapses and re-expands a nav group, hiding and showing its items', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    // All groups are expanded by default.
    expect(screen.getByRole('link', { name: 'Tasks' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Work' }));
    expect(screen.queryByRole('link', { name: 'Tasks' })).not.toBeInTheDocument();
    // Other groups are unaffected.
    expect(screen.getByRole('link', { name: 'Agents' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Work' }));
    expect(screen.getByRole('link', { name: 'Tasks' })).toBeInTheDocument();
  });

  it('persists a collapsed nav group across remounts', async () => {
    const user = userEvent.setup();
    const { unmount } = renderAuthedPage(
      <AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />,
    );

    await user.click(screen.getByRole('button', { name: 'Work' }));
    expect(screen.queryByRole('link', { name: 'Tasks' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);
    expect(screen.queryByRole('link', { name: 'Tasks' })).not.toBeInTheDocument();
  });

  it('shows every item in the icon rail even when its group is collapsed', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar projectId="7" context="project" projects={projects} currentProjectId="7" />);

    await user.click(screen.getByRole('button', { name: 'Work' }));
    expect(screen.queryByRole('link', { name: 'Tasks' })).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Collapse sidebar' }));
    expect(screen.getByRole('link', { name: 'Tasks' })).toBeInTheDocument();
  });

  // The company switcher is a Slack-style rail left of the sidebar. A
  // single-company user must see no tenancy chrome at all.
  it('shows no company rail for a single-membership user', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { currentUser: buildUser() },
    });

    expect(screen.queryByRole('navigation', { name: 'Switch company' })).not.toBeInTheDocument();
  });

  it('renders one rail tile per company, marking the current one', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { currentUser: { ...buildUser(), memberships: dualMemberships() } },
    });

    const rail = screen.getByRole('navigation', { name: 'Switch company' });
    expect(within(rail).getByRole('link', { name: /Vega Corp/ })).toHaveAttribute('aria-current', 'true');
    expect(within(rail).getByRole('link', { name: /Client Co/ })).not.toHaveAttribute('aria-current');
  });

  // A link, not a POST: Cmd/Ctrl+click opens the other company in a new tab and
  // leaves this one where it is.
  it('links each rail tile to its company', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { currentUser: { ...buildUser(), memberships: dualMemberships() } },
    });

    const rail = screen.getByRole('navigation', { name: 'Switch company' });
    expect(within(rail).getByRole('link', { name: /Client Co/ })).toHaveAttribute(
      'href',
      '/company/client-co/projects',
    );
    expect(within(rail).getByRole('link', { name: /Vega Corp/ })).toHaveAttribute(
      'href',
      '/company/vega-corp/projects',
    );
  });

  describe('with workspaces from an agency', () => {
    const agencyUser = () => ({
      ...buildUser(),
      memberships: [
        ...buildUser().memberships,
        membershipIn(11, 'Zeta Retail', { agencyId: 4, role: 'admin' }),
        membershipIn(12, 'Acme Foods', { agencyId: 4 }),
      ],
      agencies: [{ id: 4, slug: 'northwind', name: 'Northwind Partners', role: 'admin' as const }],
    });

    it('keeps every tile and adds a picker that groups the clients under the agency, own first', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
        props: { currentUser: agencyUser() },
      });

      const rail = screen.getByRole('navigation', { name: 'Switch company' });
      expect(
        within(rail)
          .getAllByRole('link')
          .map((link) => link.getAttribute('aria-label')),
      ).toEqual([
        'Northwind Partners (agency console)',
        'Vega Corp (Admin)',
        'Zeta Retail (Admin)',
        'Acme Foods (Employee)',
      ]);

      await user.click(within(rail).getByRole('button', { name: 'Find a workspace' }));

      const groups = await screen.findAllByRole('group');
      expect(groups.map((group) => group.getAttribute('aria-label'))).toEqual([
        'Your workspaces',
        'Northwind Partners',
      ]);
      const agencyGroup = screen.getByRole('group', { name: 'Northwind Partners' });
      expect(
        within(agencyGroup)
          .getAllByRole('link')
          .map((link) => link.getAttribute('aria-label')),
      ).toEqual(['Acme Foods (Employee)', 'Zeta Retail (Admin)']);
      expect(within(agencyGroup).getByRole('link', { name: 'Acme Foods (Employee)' })).toHaveAttribute(
        'href',
        '/company/acme-foods/projects',
      );
      expect(
        within(screen.getByRole('group', { name: 'Your workspaces' })).getByRole('link', { name: /Vega Corp/ }),
      ).toHaveAttribute('aria-current', 'true');
    });

    it("puts the agency's console on the rail, above the workspaces, for someone in one workspace", () => {
      renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
        props: {
          currentUser: {
            ...buildUser(),
            memberships: [buildUser().memberships[0]],
            agencies: [{ id: 4, slug: 'northwind', name: 'Northwind Partners', role: 'admin' as const }],
          },
        },
      });

      const console = screen.getByRole('link', { name: 'Northwind Partners (agency console)' });
      expect(console).toHaveAttribute('href', '/agency/northwind/dashboard');
      expect(console).not.toHaveAttribute('aria-current');
    });

    it("shows the agency's sections instead of the workspace's on its console", () => {
      renderAuthedPage(
        <AppSidebar agency={{ slug: 'northwind', name: 'Northwind Partners', state: 'active' }} projects={[]} />,
        { props: { currentUser: agencyUser() }, url: '/agency/northwind/clients/11' },
      );

      const nav = screen.getByRole('navigation', { name: 'Agency navigation' });
      expect(within(nav).getByText('Agency console')).toBeInTheDocument();
      expect(within(nav).getByRole('link', { name: 'Clients' })).toHaveAttribute('aria-current', 'page');
      expect(within(nav).getByRole('link', { name: 'Templates' })).toHaveAttribute(
        'href',
        '/agency/northwind/templates',
      );
      expect(within(nav).getByRole('link', { name: 'Needs attention' })).toHaveAttribute(
        'href',
        '/agency/northwind/attention',
      );
      expect(within(nav).queryByRole('link', { name: 'Projects' })).not.toBeInTheDocument();
      expect(within(nav).queryByRole('link', { name: 'Agents' })).not.toBeInTheDocument();
      expect(screen.getByRole('link', { name: 'Northwind Partners (agency console)' })).toHaveAttribute(
        'aria-current',
        'true',
      );
      expect(
        within(screen.getByRole('navigation', { name: 'Switch company' })).getByRole('link', {
          name: 'Vega Corp (Admin)',
        }),
      ).not.toHaveAttribute('aria-current');
    });

    it('narrows the picker to the workspaces, or the agency, the search names', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
        props: { currentUser: agencyUser() },
      });

      await user.click(screen.getByRole('button', { name: 'Find a workspace' }));
      const search = await screen.findByRole('textbox', { name: 'Search workspaces' });

      await user.type(search, 'zeta');
      expect(screen.queryByRole('group', { name: 'Your workspaces' })).not.toBeInTheDocument();
      expect(
        within(screen.getByRole('group', { name: 'Northwind Partners' }))
          .getAllByRole('link')
          .map((l) => l.getAttribute('aria-label')),
      ).toEqual(['Zeta Retail (Admin)']);

      await user.clear(search);
      await user.type(search, 'northwind');
      expect(within(screen.getByRole('group', { name: 'Northwind Partners' })).getAllByRole('link')).toHaveLength(2);

      await user.clear(search);
      await user.type(search, 'nothing like it');
      expect(screen.getByText('No workspace matches')).toBeInTheDocument();
    });

    it('lists the pinned workspaces, then the five most recently opened, then the rest in their groups', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
        props: {
          currentUser: {
            ...agencyUser(),
            memberships: [
              ...buildUser().memberships,
              membershipIn(11, 'Zeta Retail', { agencyId: 4, role: 'admin', pinnedAt: at('09') }),
              membershipIn(12, 'Orion Labs', { pinnedAt: at('08'), lastOpenedAt: at('12') }),
              membershipIn(13, 'Acme Foods', { agencyId: 4, lastOpenedAt: at('10') }),
              membershipIn(14, 'Client Co', { lastOpenedAt: at('11') }),
              membershipIn(15, 'Borealis', { lastOpenedAt: at('05') }),
              membershipIn(16, 'Cobalt', { lastOpenedAt: at('06') }),
              membershipIn(17, 'Ember', { lastOpenedAt: at('07') }),
              membershipIn(18, 'Fjord', { lastOpenedAt: at('04') }),
              membershipIn(19, 'Kappa Health', { agencyId: 4 }),
            ],
          },
        },
      });

      await user.click(screen.getByRole('button', { name: 'Find a workspace' }));

      const groups = await screen.findAllByRole('group');
      expect(groups.map((group) => group.getAttribute('aria-label'))).toEqual([
        'Pinned',
        'Recent',
        'Your workspaces',
        'Northwind Partners',
      ]);
      expect(workspaceNames(screen.getByRole('group', { name: 'Pinned' }))).toEqual(['Orion Labs', 'Zeta Retail']);
      expect(workspaceNames(screen.getByRole('group', { name: 'Recent' }))).toEqual([
        'Client Co',
        'Acme Foods',
        'Ember',
        'Cobalt',
        'Borealis',
      ]);
      expect(workspaceNames(screen.getByRole('group', { name: 'Your workspaces' }))).toEqual(['Fjord', 'Vega Corp']);
      expect(workspaceNames(screen.getByRole('group', { name: 'Northwind Partners' }))).toEqual(['Kappa Health']);

      await user.type(screen.getByRole('textbox', { name: 'Search workspaces' }), 'northwind');
      expect(screen.getAllByRole('group').map((group) => group.getAttribute('aria-label'))).toEqual([
        'Pinned',
        'Recent',
        'Northwind Partners',
      ]);
      expect(workspaceNames(screen.getByRole('group', { name: 'Pinned' }))).toEqual(['Zeta Retail']);
      expect(workspaceNames(screen.getByRole('group', { name: 'Recent' }))).toEqual(['Acme Foods']);
    });

    it('pins and unpins a workspace from the picker without opening it', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
        props: {
          currentUser: {
            ...agencyUser(),
            memberships: [
              ...buildUser().memberships,
              membershipIn(11, 'Zeta Retail', { agencyId: 4, role: 'admin', pinnedAt: at('09') }),
              membershipIn(12, 'Acme Foods', { agencyId: 4 }),
            ],
          },
        },
      });

      await user.click(screen.getByRole('button', { name: 'Find a workspace' }));
      const pin = await screen.findByRole('button', { name: 'Pin Acme Foods' });
      expect(pin).toHaveAttribute('aria-pressed', 'false');
      await user.click(pin);

      expect(router.patch).toHaveBeenCalledWith(
        '/company/memberships/12/pin',
        { pinned: true },
        { preserveScroll: true, preserveState: true },
      );

      const unpin = screen.getByRole('button', { name: 'Unpin Zeta Retail' });
      expect(unpin).toHaveAttribute('aria-pressed', 'true');
      await user.click(unpin);

      expect(router.patch).toHaveBeenLastCalledWith(
        '/company/memberships/11/pin',
        { pinned: false },
        { preserveScroll: true, preserveState: true },
      );
      expect(screen.getByRole('textbox', { name: 'Search workspaces' })).toBeInTheDocument();
    });

    it('links each agency to its console, and to what needs attention, from the user menu', async () => {
      const user = userEvent.setup();
      renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
        props: { currentUser: agencyUser() },
      });

      await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

      expect(await screen.findByRole('menuitem', { name: 'Northwind Partners console' })).toHaveAttribute(
        'href',
        '/agency/northwind',
      );
      expect(screen.getByRole('menuitem', { name: 'Needs attention' })).toHaveAttribute('href', '/attention');
    });
  });

  it('offers no agency console or attention item to someone in no agency', async () => {
    const user = userEvent.setup();
    renderAuthedPage(<AppSidebar context="company" projects={[]} />, {
      props: { currentUser: buildUser() },
    });

    await user.click(screen.getByRole('button', { name: /Cassia Vega/ }));

    expect(await screen.findByRole('menuitem', { name: 'Sign Out' })).toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: /console/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('menuitem', { name: 'Needs attention' })).not.toBeInTheDocument();
  });

  it('keeps the first own workspaces and the current one on the rail past a handful, the rest in the picker', async () => {
    const user = userEvent.setup();
    const memberships = Array.from({ length: 9 }, (_, index) => membershipIn(index + 1, `Workspace ${index + 1}`));
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: {
        currentUser: { ...buildUser(), memberships, currentCompany: memberships[8].company },
      },
    });

    const rail = screen.getByRole('navigation', { name: 'Switch company' });
    expect(
      within(rail)
        .getAllByRole('link')
        .map((link) => link.getAttribute('aria-label')),
    ).toEqual([
      'Workspace 1 (Employee)',
      'Workspace 2 (Employee)',
      'Workspace 3 (Employee)',
      'Workspace 4 (Employee)',
      'Workspace 5 (Employee)',
      'Workspace 6 (Employee)',
      'Workspace 9 (Employee)',
    ]);

    await user.click(within(rail).getByRole('button', { name: 'Find a workspace' }));
    expect(within(await screen.findByRole('group', { name: 'Your workspaces' })).getAllByRole('link')).toHaveLength(9);
  });

  it('puts the pinned, then the recent, then their own workspaces on the rail past a handful', () => {
    const shortlisted: Record<number, Partial<Membership>> = {
      2: { lastOpenedAt: at('11') },
      7: { pinnedAt: at('08') },
      8: { lastOpenedAt: at('10') },
    };
    const memberships = [
      ...Array.from({ length: 9 }, (_, index) =>
        membershipIn(index + 1, `Workspace ${index + 1}`, shortlisted[index + 1]),
      ),
      membershipIn(10, 'Zeta Retail', { agencyId: 4, role: 'admin', pinnedAt: at('09') }),
    ];
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: {
        currentUser: {
          ...buildUser(),
          memberships,
          currentCompany: memberships[8].company,
          agencies: [{ id: 4, slug: 'northwind', name: 'Northwind Partners', role: 'admin' as const }],
        },
      },
    });

    const rail = screen.getByRole('navigation', { name: 'Switch company' });
    expect(
      within(rail)
        .getAllByRole('link')
        .map((link) => link.getAttribute('aria-label')),
    ).toEqual([
      'Northwind Partners (agency console)',
      'Workspace 7 (Employee)',
      'Zeta Retail (Admin)',
      'Workspace 2 (Employee)',
      'Workspace 8 (Employee)',
      'Workspace 1 (Employee)',
      'Workspace 3 (Employee)',
      'Workspace 9 (Employee)',
    ]);
  });

  it('offers no picker to someone in a couple of their own workspaces', () => {
    renderAuthedPage(<AppSidebar context="company" projects={projects} />, {
      props: { currentUser: { ...buildUser(), memberships: dualMemberships() } },
    });

    expect(screen.queryByRole('button', { name: 'Find a workspace' })).not.toBeInTheDocument();
  });

  it('lists favorites before non-favorites in the workspace switcher', async () => {
    const user = userEvent.setup();
    renderAuthedPage(
      <AppSidebar
        context="company"
        projects={[
          { id: 1, name: 'Alpha', slug: 'alpha', state: 'active', favorite: false },
          { id: 2, name: 'Zeta', slug: 'zeta', state: 'active', favorite: true },
        ]}
      />,
    );

    await user.click(screen.getByRole('button', { name: /All Projects/ }));
    await screen.findByRole('link', { name: /Zeta/ });

    const projectLinks = screen
      .getAllByRole('link')
      .filter((el) => /\/company\/projects\/\d+$/.test(el.getAttribute('href') ?? ''));
    expect(projectLinks.map((el) => el.getAttribute('href'))).toEqual(['/company/projects/2', '/company/projects/1']);
  });

  it('offers a favorite control on every project in the workspace switcher', async () => {
    const user = userEvent.setup();
    renderAuthedPage(
      <AppSidebar
        context="company"
        projects={[
          { id: 1, name: 'Alpha', slug: 'alpha', state: 'active', favorite: false },
          { id: 2, name: 'Zeta', slug: 'zeta', state: 'active', favorite: true },
        ]}
      />,
    );

    await user.click(screen.getByRole('button', { name: /All Projects/ }));

    expect(await screen.findByRole('button', { name: 'Add Alpha to favorites' })).toHaveAttribute(
      'aria-pressed',
      'false',
    );
    expect(screen.getByRole('button', { name: 'Remove Zeta from favorites' })).toHaveAttribute('aria-pressed', 'true');
  });

  it('favorites a project from the workspace switcher without closing the popover', async () => {
    const user = userEvent.setup();
    renderAuthedPage(
      <AppSidebar
        context="company"
        projects={[{ id: 5, name: 'Acme', slug: 'acme', state: 'active', favorite: false }]}
      />,
    );

    await user.click(screen.getByRole('button', { name: /All Projects/ }));
    await user.click(await screen.findByRole('button', { name: 'Add Acme to favorites' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/test-company/projects/5/favorite',
      {},
      { preserveScroll: true, preserveState: true },
    );
    // Popover stays open so the user can keep starring.
    expect(screen.getByRole('button', { name: 'Add Acme to favorites' })).toBeInTheDocument();
  });

  it('unfavorites a project from the workspace switcher', async () => {
    const user = userEvent.setup();
    renderAuthedPage(
      <AppSidebar
        context="company"
        projects={[{ id: 5, name: 'Acme', slug: 'acme', state: 'active', favorite: true }]}
      />,
    );

    await user.click(screen.getByRole('button', { name: /All Projects/ }));
    await user.click(await screen.findByRole('button', { name: 'Remove Acme from favorites' }));

    expect(router.delete).toHaveBeenCalledWith('/company/test-company/projects/5/favorite', {
      preserveScroll: true,
      preserveState: true,
    });
  });

  it('hides archived projects from the workspace switcher', async () => {
    const user = userEvent.setup();
    renderAuthedPage(
      <AppSidebar
        context="company"
        projects={[
          { id: 1, name: 'Active One', slug: 'active-one', state: 'active', favorite: false },
          { id: 2, name: 'Old One', slug: 'old-one', state: 'archived', favorite: true },
        ]}
      />,
    );

    await user.click(screen.getByRole('button', { name: /All Projects/ }));

    expect(await screen.findByRole('link', { name: /Active One/ })).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /Old One/ })).not.toBeInTheDocument();
  });
});

function dualMemberships(): Membership[] {
  return [
    ...buildUser().memberships,
    {
      id: 2,
      role: 'viewer',
      state: 'active',
      company: {
        id: 2,
        name: 'Client Co',
        slug: 'client-co',
        emailDomain: 'client-co.test',
        logoUrl: null,
        primaryColor: null,
        secondaryColor: null,
      },
      agencyId: null,
      pinnedAt: null,
      lastOpenedAt: null,
    },
  ];
}

function membershipIn(id: number, name: string, overrides: Partial<Membership> = {}): Membership {
  const slug = name.toLowerCase().replace(/\s+/g, '-');
  return {
    id,
    role: 'employee',
    state: 'active',
    company: {
      id,
      name,
      slug,
      emailDomain: `${slug}.test`,
      logoUrl: null,
      primaryColor: null,
      secondaryColor: null,
    },
    agencyId: null,
    pinnedAt: null,
    lastOpenedAt: null,
    ...overrides,
  };
}

function at(hour: string): string {
  return `2026-12-08T${hour}:00:00Z`;
}

function workspaceNames(group: HTMLElement): string[] {
  return within(group)
    .getAllByRole('link')
    .map((link) => (link.getAttribute('aria-label') ?? '').replace(/ \(\w+\)$/, ''));
}

function buildUser() {
  return {
    id: 2,
    email: 'cassia@example.com',
    name: 'Cassia Vega',
    state: 'active',
    position: null,
    preferredAgentLanguage: 'en',
    selectedAgents: [],
    onboardingState: 'completed',
    onboardingCompletedAt: null,
    defaultAgentRuntime: null,
    configuredAgents: [],
    agentCredentials: [],
    currentRole: 'admin' as const,
    currentCompany: {
      id: 1,
      name: 'Vega Corp',
      slug: 'vega-corp',
      emailDomain: 'example.com',
      logoUrl: null,
      primaryColor: null,
      secondaryColor: null,
    },
    memberships: [
      {
        id: 1,
        role: 'admin' as const,
        state: 'active' as const,
        company: {
          id: 1,
          name: 'Vega Corp',
          slug: 'vega-corp',
          emailDomain: 'example.com',
          logoUrl: null,
          primaryColor: null,
          secondaryColor: null,
        },
        agencyId: null,
        pinnedAt: null,
        lastOpenedAt: null,
      },
    ],
    agencies: [] as { id: number; slug: string; name: string; role: 'admin' | 'member' }[],
  };
}

function renderWithAgent(ui: ReactElement) {
  return renderAuthedPage(ui, {
    props: { currentUser: { ...buildUser(), configuredAgents: ['claude_code' as const] } },
  });
}
