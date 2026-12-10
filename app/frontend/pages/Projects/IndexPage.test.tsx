import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildProject } from 'test/factories/project';
import { buildSharedPermissions } from 'test/factories/sharedProps';
import { makeFormStub, renderAuthedPage, screen, userEvent, within } from 'test/renderPage';
import type Project from 'types/generated/Project';

import IndexPage from './IndexPage';

// Delegates to the typed factory so the Project drift contract applies here too.
// buildProject defaults description to null; the local builder defaulted it to
// 'First project', so we keep that exact value as an override to preserve the field
// values the search-by-description tests rely on.
const project = (overrides: Partial<Project> = {}): Project =>
  buildProject({ description: 'First project', ...overrides });

// Stat number and label render as separate elements (different fonts), so their
// combined text is split across nodes — match on the element whose own text equals it.
const withText = (text: string) => (_content: string, element: Element | null) =>
  element?.textContent === text && element.children.length === 2;

describe('Projects/IndexPage', () => {
  it('renders the empty state with a create CTA when there are no projects', () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [] } });

    expect(screen.getByText('No projects yet')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Create Your First Project' })).toBeInTheDocument();
  });

  it('offers a viewer no way to create a project', () => {
    renderAuthedPage(<IndexPage />, {
      props: { projects: [], permissions: buildSharedPermissions({ isAdmin: false, canWrite: false }) },
    });

    expect(screen.getByText('You have not been added to a project yet.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Create/ })).not.toBeInTheDocument();
  });

  it('lists projects and filters them by the search query', async () => {
    renderAuthedPage(<IndexPage />, {
      props: { projects: [project({ id: 1, name: 'Acme' }), project({ id: 2, name: 'Globex', slug: 'globex' })] },
    });

    expect(screen.getByText('Acme')).toBeInTheDocument();
    expect(screen.getByText('Globex')).toBeInTheDocument();

    await userEvent.type(screen.getByPlaceholderText('Search projects...'), 'glob');

    expect(screen.queryByText('Acme')).not.toBeInTheDocument();
    expect(screen.getByText('Globex')).toBeInTheDocument();
  });

  it('UC-2.1: says nothing about workers while nothing waits', () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 1, name: 'Acme' })], waiting: null } });

    expect(screen.queryByText(/waiting for a worker/)).not.toBeInTheDocument();
    expect(screen.queryByText(/waiting$/)).not.toBeInTheDocument();
  });

  it('UC-2.2: says how many sessions wait and for how long, and marks the projects they wait in', () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [project({ id: 1, name: 'Acme' }), project({ id: 2, name: 'Globex', slug: 'globex' })],
        waiting: {
          count: 3,
          oldestSince: new Date(Date.now() - 42 * 60_000).toISOString(),
          projects: [{ projectId: 2, count: 3 }],
        },
      },
    });

    expect(screen.getByText(/3 sessions are waiting for a worker, the longest for 42 minutes\./)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /See workers/ })).toBeInTheDocument();
    expect(screen.getAllByText('3 waiting')).toHaveLength(1);
  });

  it('UC-5.1: suggests adding workers under the waiting line when the server says so', () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [project({ id: 1, name: 'Acme' })],
        waiting: {
          count: 1,
          oldestSince: new Date(Date.now() - 6 * 60_000).toISOString(),
          projects: [{ projectId: 1, count: 1 }],
          addWorkers: { kind: 'ask_owner' },
        },
      },
    });

    expect(screen.getByText('Ask an owner to add workers.')).toBeInTheDocument();
  });

  it('shows the "no projects found" state when the search matches nothing', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ name: 'Acme' })] } });

    await userEvent.type(screen.getByPlaceholderText('Search projects...'), 'zzz');

    expect(screen.getByText('No projects found')).toBeInTheDocument();
  });

  it('navigates to the project when a card is opened', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 7, name: 'Acme' })] } });

    await userEvent.click(screen.getByRole('button', { name: /open/i }));

    expect(router.visit).toHaveBeenCalledWith('/company/projects/7');
  });

  it('matches projects by description, not just name', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Acme', description: 'rocket fuel research' }),
          project({ id: 2, name: 'Globex', slug: 'globex', description: 'banking ledger' }),
        ],
      },
    });

    await userEvent.type(screen.getByPlaceholderText('Search projects...'), 'rocket');

    expect(screen.getByText('Acme')).toBeInTheDocument();
    expect(screen.queryByText('Globex')).not.toBeInTheDocument();
  });

  it('does not show search/sort controls in the empty state', () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [] } });

    expect(screen.queryByPlaceholderText('Search projects...')).not.toBeInTheDocument();
  });

  it('sorts projects alphabetically by name by default', () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [project({ id: 1, name: 'Zeta', slug: 'zeta' }), project({ id: 2, name: 'Alpha', slug: 'alpha' })],
      },
    });

    const names = screen.getAllByText(/^(Alpha|Zeta)$/).map((el) => el.textContent);
    expect(names).toEqual(['Alpha', 'Zeta']);
  });

  it('reorders cards when sorting by "Newest first"', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Alpha', slug: 'alpha', createdAt: '2026-01-01T00:00:00Z' }),
          project({ id: 2, name: 'Zeta', slug: 'zeta', createdAt: '2026-05-01T00:00:00Z' }),
        ],
      },
    });

    // Default name sort puts Alpha first.
    expect(screen.getAllByText(/^(Alpha|Zeta)$/).map((el) => el.textContent)).toEqual(['Alpha', 'Zeta']);

    await userEvent.click(screen.getByDisplayValue('Name'));
    await userEvent.click(screen.getByRole('option', { name: 'Newest first' }));

    // Zeta is newer (May) so it now comes first.
    expect(screen.getAllByText(/^(Alpha|Zeta)$/).map((el) => el.textContent)).toEqual(['Zeta', 'Alpha']);
  });

  it('sorts by last activity, pushing projects without activity to the end', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Quiet', slug: 'quiet', lastActivityAt: null }),
          project({ id: 2, name: 'Busy', slug: 'busy', lastActivityAt: '2026-06-01T00:00:00Z' }),
        ],
      },
    });

    await userEvent.click(screen.getByDisplayValue('Name'));
    await userEvent.click(screen.getByRole('option', { name: 'Last activity' }));

    // Busy has activity so it sorts before the activity-less Quiet.
    expect(screen.getAllByText(/^(Busy|Quiet)$/).map((el) => el.textContent)).toEqual(['Busy', 'Quiet']);
  });

  it('lists favorites before non-favorites, whatever the sort mode', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Alpha', slug: 'alpha', createdAt: '2026-05-01T00:00:00Z' }),
          project({ id: 2, name: 'Zeta', slug: 'zeta', createdAt: '2026-01-01T00:00:00Z', favorite: true }),
        ],
      },
    });

    // Favorited Zeta leads even though the default sort is alphabetical.
    expect(screen.getAllByText(/^(Alpha|Zeta)$/).map((el) => el.textContent)).toEqual(['Zeta', 'Alpha']);

    // ...and still leads under "Newest first", where Alpha is the newer project.
    await userEvent.click(screen.getByDisplayValue('Name'));
    await userEvent.click(screen.getByRole('option', { name: 'Newest first' }));

    expect(screen.getAllByText(/^(Alpha|Zeta)$/).map((el) => el.textContent)).toEqual(['Zeta', 'Alpha']);
  });

  it('favorites a project from its tile', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 5, name: 'Acme' })] } });

    await userEvent.click(screen.getByRole('button', { name: 'Add Acme to favorites' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/5/favorite',
      {},
      { preserveScroll: true, preserveState: true },
    );
  });

  it('unfavorites a project that is already a favorite', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 5, name: 'Acme', favorite: true })] } });

    await userEvent.click(screen.getByRole('button', { name: 'Remove Acme from favorites' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/5/favorite', {
      preserveScroll: true,
      preserveState: true,
    });
  });

  it('opens the create modal from the header button', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project()] } });

    await userEvent.click(screen.getByRole('button', { name: 'Create Project' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByText('Create New Project')).toBeInTheDocument();
    expect(within(dialog).getByText('Project Name')).toBeInTheDocument();
    expect(within(dialog).getByRole('button', { name: 'Create' })).toBeInTheDocument();
  });

  it('opens the create modal from the empty-state CTA', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [] } });

    await userEvent.click(screen.getByRole('button', { name: 'Create Your First Project' }));

    expect(await screen.findByText('Create New Project')).toBeInTheDocument();
  });

  it('keeps the create button disabled while the project name is empty', async () => {
    renderAuthedPage(<IndexPage />, {
      props: { projects: [project()] },
      form: makeFormStub({ name: '', description: '' }),
    });

    await userEvent.click(screen.getByRole('button', { name: 'Create Project' }));

    const dialog = await screen.findByRole('dialog');
    expect(within(dialog).getByRole('button', { name: 'Create' })).toBeDisabled();
  });

  it('submits the create form with a valid project name', async () => {
    const form = makeFormStub({ name: 'Rocketship', description: 'to the moon' });
    renderAuthedPage(<IndexPage />, { props: { projects: [project()] }, form });

    await userEvent.click(screen.getByRole('button', { name: 'Create Project' }));

    const dialog = await screen.findByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Create' }));

    expect(form.post).toHaveBeenCalledWith('/company/test-company/projects', expect.any(Object));
  });

  it('navigates to project settings from the card settings action', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 42, name: 'Acme' })] } });

    await userEvent.click(screen.getByRole('button', { name: /settings/i }));

    expect(router.visit).toHaveBeenCalledWith('/company/projects/42/settings');
  });

  it('renders pluralized stat labels and a member avatar group on a card', () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Acme', sessionsCount: 1, workflowsCount: 3, boardTasksCount: 0, membersCount: 2 }),
        ],
      },
    });

    expect(screen.getByText(withText('1 session'))).toBeInTheDocument();
    expect(screen.getByText(withText('3 workflows'))).toBeInTheDocument();
    expect(screen.getByText(withText('0 tasks'))).toBeInTheDocument();
    expect(screen.getByLabelText('2 members')).toBeInTheDocument();
  });

  it('hides archived projects by default and shows them under the Archived filter', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Active One', state: 'active' }),
          project({ id: 2, name: 'Old One', slug: 'old-one', state: 'archived' }),
        ],
      },
    });

    expect(screen.getByText('Active One')).toBeInTheDocument();
    expect(screen.queryByText('Old One')).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('radio', { name: 'Archived' }));

    expect(screen.queryByText('Active One')).not.toBeInTheDocument();
    expect(screen.getByText('Old One')).toBeInTheDocument();
  });

  it('shows an empty state when the selected filter has no matching projects', async () => {
    renderAuthedPage(<IndexPage />, { props: { projects: [project({ id: 1, name: 'Acme', state: 'active' })] } });

    await userEvent.click(screen.getByRole('radio', { name: 'Archived' }));

    expect(screen.getByText('No archived projects')).toBeInTheDocument();
  });

  it('updates the result count as the filter changes', async () => {
    renderAuthedPage(<IndexPage />, {
      props: {
        projects: [
          project({ id: 1, name: 'Active One', state: 'active' }),
          project({ id: 2, name: 'Old One', slug: 'old-one', state: 'archived' }),
        ],
      },
    });

    expect(screen.getByText('1', { selector: 'span' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('radio', { name: 'All' }));

    expect(screen.getByText('2', { selector: 'span' })).toBeInTheDocument();
  });
});
