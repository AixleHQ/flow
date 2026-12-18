import '@testing-library/jest-dom/vitest';
import { notifications } from '@mantine/notifications';
import { beforeEach, describe, expect, it } from 'vitest';

import { buildSharedSettings, buildSharedTrial, buildSharedUser } from 'test/factories/sharedProps';
import { renderAuthedPage, screen, waitFor, within } from 'test/renderPage';

import { AuthLayout } from './AuthLayout';

describe('AuthLayout flash notifications', () => {
  // Notifications live in a global Mantine store; a persistent (autoClose:false)
  // notice from one test would otherwise leak into the next.
  beforeEach(() => notifications.clean());

  it('shows a persistent "needs setup" notification from flash.needsSetup (camelCased key)', async () => {
    const needsSetupLine =
      'Secrets, assets, repositories and integrations are not copied — add/connect them in the project as needed.';

    renderAuthedPage(<AuthLayout>{<div>content</div>}</AuthLayout>, {
      props: { flash: { notice: 'Copied', needsSetup: [needsSetupLine] } },
    });

    // Regression: Inertia camelizes prop keys, so the Rails `needs_setup` flash arrives as
    // `needsSetup`. Reading the snake_case key silently missed it and the notice never rendered.
    await waitFor(() => {
      expect(screen.getByText('Some resources need setup')).toBeInTheDocument();
    });
    expect(screen.getByText(needsSetupLine)).toBeInTheDocument();
  });

  it('shows an informational flash.info, such as the board a missing key fell back to', async () => {
    renderAuthedPage(<AuthLayout>{<div>content</div>}</AuthLayout>, {
      props: { flash: { info: 'There is no board OPS in this project. Opened Design.' } },
    });

    expect(await screen.findByText('There is no board OPS in this project. Opened Design.')).toBeInTheDocument();
  });

  it('does not fire a needs-setup notice when flash has no needsSetup', async () => {
    renderAuthedPage(<AuthLayout>{<div>content</div>}</AuthLayout>, { props: { flash: {} } });

    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(screen.queryByText('Some resources need setup')).not.toBeInTheDocument();
  });
});

describe('AuthLayout footer', () => {
  const expectDocsLinkInFooter = () => {
    const docs = within(screen.getByRole('contentinfo')).getByRole('link', { name: 'Docs' });
    expect(docs).toHaveAttribute('href', '/docs');
    expect(docs).toHaveAttribute('target', '_blank');
    expect(docs).toHaveAttribute('rel', expect.stringContaining('noopener'));
  };

  it('links the legal documents where they are published', () => {
    renderAuthedPage(<AuthLayout>{<div>content</div>}</AuthLayout>, {
      props: { settings: buildSharedSettings({ legalPages: true }) },
    });

    expect(screen.getByRole('contentinfo')).toContainElement(
      screen.getByRole('link', { name: 'Aixle User Terms of Use' }),
    );
    expectDocsLinkInFooter();
  });

  it('has no legal links where none are published, but still links the docs', () => {
    renderAuthedPage(<AuthLayout>{<div>content</div>}</AuthLayout>);

    expect(screen.queryByRole('link', { name: 'Aixle User Terms of Use' })).not.toBeInTheDocument();
    expectDocsLinkInFooter();
  });
});

describe('AuthLayout on the agency console', () => {
  const agency = { slug: 'northwind', name: 'Northwind Partners', state: 'active' as const };

  it("shows the agency's sidebar to a person of its staff in no workspace, and no workspace's trial", () => {
    renderAuthedPage(<AuthLayout agency={agency}>{<div>content</div>}</AuthLayout>, {
      props: {
        currentUser: {
          ...buildSharedUser(),
          onboardingState: 'step1',
          memberships: [],
          agencies: [{ id: 4, slug: 'northwind', name: 'Northwind Partners', role: 'admin' as const }],
        },
        trial: buildSharedTrial(),
      },
      url: '/agency/northwind/dashboard',
    });

    expect(screen.getByRole('navigation', { name: 'Agency navigation' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Dashboard' })).toHaveAttribute('aria-current', 'page');
    expect(screen.queryByRole('status')).not.toBeInTheDocument();
  });
});
