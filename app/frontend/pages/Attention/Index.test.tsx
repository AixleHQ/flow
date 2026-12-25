import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildAgencyPageProps } from 'test/factories/agencyConsole';
import { renderAuthedPage, screen, within } from 'test/renderPage';

import AttentionIndex from './Index';

type Item = Parameters<typeof AttentionIndex>[0]['items'][number];

const item = (overrides: Partial<Item> = {}): Item => ({
  kind: 'failed_run',
  companyId: 1,
  companyName: 'Acme Foods',
  companySlug: 'acme-foods',
  title: 'Nightly import failed',
  detail: 'Data',
  at: '2026-12-08T08:00:00Z',
  path: '/company/acme-foods/projects/3/workflow_runs/40',
  ...overrides,
});

const items: Item[] = [
  item(),
  item({
    kind: 'quota_stop',
    title: 'Review stopped on a provider quota',
    path: '/company/acme-foods/projects/3/workflow_runs/41',
  }),
  item({ title: 'Deploy failed', path: '/company/acme-foods/projects/3/workflow_runs/42' }),
  item({
    kind: 'trial_ending',
    companyId: 2,
    companyName: 'Zeta Retail',
    companySlug: 'zeta-retail',
    title: "Zeta Retail's trial ends in 2 days",
    detail: null,
    path: '/company/zeta-retail/settings/billing',
  }),
];

const render = (pageItems: Item[]) => {
  const props = { items: pageItems };
  return renderAuthedPage(<AttentionIndex {...props} />, { props });
};

describe('Attention/Index', () => {
  it('groups what needs attention by workspace, each with its counts by kind', () => {
    render(items);

    expect(screen.getByRole('heading', { name: 'Needs attention' })).toBeInTheDocument();

    const acme = screen.getByRole('region', { name: 'Acme Foods' });
    expect(within(acme).getByText('2 failed runs')).toBeInTheDocument();
    expect(within(acme).getByText('1 quota stop')).toBeInTheDocument();
    expect(within(acme).getAllByRole('listitem')).toHaveLength(3);

    const zeta = screen.getByRole('region', { name: 'Zeta Retail' });
    expect(within(zeta).getByText('1 trial ending')).toBeInTheDocument();
    expect(within(zeta).getAllByRole('listitem')).toHaveLength(1);
  });

  it('links every item into its workspace', () => {
    render(items);

    expect(screen.getByRole('link', { name: 'Nightly import failed' })).toHaveAttribute(
      'href',
      '/company/acme-foods/projects/3/workflow_runs/40',
    );
    expect(screen.getByRole('link', { name: "Zeta Retail's trial ends in 2 days" })).toHaveAttribute(
      'href',
      '/company/zeta-retail/settings/billing',
    );
  });

  it('says so when nothing needs the person', () => {
    render([]);

    expect(screen.getByText('Nothing needs you')).toBeInTheDocument();
    expect(screen.queryByRole('region')).not.toBeInTheDocument();
  });

  it("stays in the agency console's shell when opened from it, over the agency's clients", () => {
    const props = { ...buildAgencyPageProps({ name: 'Northwind Partners' }), items: [item()] };
    renderAuthedPage(<AttentionIndex items={props.items} />, { props, url: '/agency/northwind/attention' });

    expect(screen.getByText(/Across Northwind Partners's clients you work in/)).toBeInTheDocument();
    expect(
      within(screen.getByRole('navigation', { name: 'Agency navigation' })).getByRole('link', {
        name: 'Needs attention',
      }),
    ).toHaveAttribute('aria-current', 'page');
  });
});
